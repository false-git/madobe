import Foundation
import Observation
import os

@MainActor
@Observable
final class SlideshowController {
    private(set) var configuration: SlideshowConfiguration
    private(set) var isPlaying = false
    private(set) var isPaused = false
    private(set) var sequence: [Int64] = []
    private(set) var currentIndex = 0
    private(set) var message: String?
    private(set) var isTransitioning = false
    private(set) var isWaitingForVideo = false

    private let defaults: UserDefaults
    private let shuffle = SessionShuffle()

    @ObservationIgnored private var failedIDs: Set<Int64> = []
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var timerGeneration = 0
    @ObservationIgnored private var isPlayable: @MainActor (Int64) -> Bool = { _ in true }
    @ObservationIgnored private var isDisplayed: @MainActor (Int64) -> Bool = { _ in false }
    @ObservationIgnored private var mediaKind: @MainActor (Int64) -> SlideshowMediaKind = { _ in .image }
    @ObservationIgnored private var videoDurationMS: @MainActor (Int64) -> Int64? = { _ in nil }
    @ObservationIgnored private var onShow: @MainActor (Int64) -> Void = { _ in }
    @ObservationIgnored private var onStop: (@MainActor () -> Void)?
    @ObservationIgnored private var onNextCollection: (@MainActor () async -> SlideshowSequenceSource?)?
    @ObservationIgnored private var displayStart: ContinuousClock.Instant?
    @ObservationIgnored private var displayInterval: OSSignpostIntervalState?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        configuration = SlideshowSettings.load(from: defaults)
    }

    var intervalSeconds: Double { configuration.intervalSeconds }
    var endBehavior: SlideshowEndBehavior { configuration.endBehavior }
    var isShuffled: Bool { configuration.isShuffled }
    var isActive: Bool { isPlaying || isPaused }

    var currentImageID: Int64? {
        guard sequence.indices.contains(currentIndex) else { return nil }
        return sequence[currentIndex]
    }

    func start(
        imageIDs: [Int64],
        startingAt imageID: Int64?,
        canShuffle: Bool,
        isPlayable: @escaping @MainActor (Int64) -> Bool,
        isDisplayed: @escaping @MainActor (Int64) -> Bool = { _ in false },
        onShow: @escaping @MainActor (Int64) -> Void,
        onStop: @escaping @MainActor () -> Void = {},
        mediaKind: @escaping @MainActor (Int64) -> SlideshowMediaKind = { _ in .image },
        videoDurationMS: @escaping @MainActor (Int64) -> Int64? = { _ in nil },
        onNextCollection: (@MainActor () async -> SlideshowSequenceSource?)? = nil
    ) {
        configuration = SlideshowSettings.load(from: defaults)
        stopTimer()
        failedIDs.removeAll()
        self.isPlayable = isPlayable
        self.isDisplayed = isDisplayed
        self.onShow = onShow
        self.onStop = onStop
        self.mediaKind = mediaKind
        self.videoDurationMS = videoDurationMS
        self.onNextCollection = onNextCollection
        isWaitingForVideo = false

        sequence = makeSequence(from: imageIDs, canShuffle: canShuffle)
        message = nil
        isTransitioning = false

        guard !sequence.isEmpty else {
            isPlaying = false
            isPaused = false
            return
        }

        let startIndex = imageID.flatMap { sequence.firstIndex(of: $0) } ?? 0
        guard let playable = firstPlayableIndex(startingAt: startIndex, allowWrap: true) else {
            sequence = []
            isPlaying = false
            isPaused = false
            message = "再生できる画像がありません。"
            return
        }

        currentIndex = playable
        isPlaying = true
        isPaused = false
        beginDisplayMeasurement()
        onShow(sequence[playable])
        if isDisplayed(sequence[playable]) {
            noteDisplayed(imageID: sequence[playable])
        }
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        isPaused = true
        stopTimer()
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        isPlaying = true
        if isWaitingForVideo {
            return
        }
        if let imageID = currentImageID,
           mediaKind(imageID) == .video,
           (videoDurationMS(imageID) ?? 0) > 0 {
            isWaitingForVideo = true
            return
        }
        scheduleTimer()
    }

    /// `notify` はM9-1のキャッシュ全消去用。シャッフル切替の
    /// stop→start のように、続けて再生を始める経路では false にする。
    func stop(message: String? = nil, notify: Bool = true) {
        let wasActive = isActive
        finishDisplayMeasurement()
        stopTimer()
        isPlaying = false
        isPaused = false
        isTransitioning = false
        isWaitingForVideo = false
        sequence = []
        currentIndex = 0
        failedIDs.removeAll()
        onNextCollection = nil
        self.message = message

        let handler = onStop
        onStop = nil
        if notify, wasActive {
            handler?()
        }
    }

    /// 画像が表示されたらタイマーを開始する。間隔は表示完了から数える。
    /// 動画で尺がある場合は再生終了まで待ち、タイマーを開始しない。
    func noteDisplayed(imageID: Int64) {
        guard isPlaying, !isPaused, !isTransitioning else { return }
        guard let index = sequence.firstIndex(of: imageID) else { return }
        currentIndex = index
        finishDisplayMeasurement()

        if mediaKind(imageID) == .video, (videoDurationMS(imageID) ?? 0) > 0 {
            isWaitingForVideo = true
            stopTimer()
            return
        }

        isWaitingForVideo = false
        scheduleTimer()
    }

    /// 表示に失敗した画像を記録し、次の再生可能画像へ進む。
    func noteDisplayFailed(imageID: Int64) async {
        guard isPlaying, !isPaused else { return }
        guard imageID == currentImageID else { return }
        guard failedIDs.insert(imageID).inserted else { return }
        isWaitingForVideo = false
        finishDisplayMeasurement()
        await advanceAutomatically()
    }

    /// スライドショー中の動画が1回再生し終わったら次へ進む。
    func noteVideoFinished(imageID: Int64) async {
        guard isPlaying, !isPaused, !isTransitioning else { return }
        guard imageID == currentImageID, isWaitingForVideo else { return }
        isWaitingForVideo = false
        finishDisplayMeasurement()
        await advanceAutomatically()
    }

    /// 手動送りの前にタイマーを止める。次の表示完了で数え直す。
    func noteManualAdvance() {
        guard isActive else { return }
        isWaitingForVideo = false
        stopTimer()
    }

    func setIntervalSeconds(_ value: Double) {
        var updated = configuration
        updated.intervalSeconds = SlideshowSettings.clampInterval(value)
        configuration = updated
        SlideshowSettings.save(updated, to: defaults)

        if isPlaying, !isPaused {
            scheduleTimer()
        }
    }

    func setEndBehavior(_ behavior: SlideshowEndBehavior) {
        var updated = configuration
        updated.endBehavior = behavior
        configuration = updated
        SlideshowSettings.save(updated, to: defaults)
    }

    func setShuffled(_ value: Bool) {
        var updated = configuration
        updated.isShuffled = value
        configuration = updated
        SlideshowSettings.save(updated, to: defaults)
    }

    // MARK: - Timer

    private func scheduleTimer() {
        stopTimer()
        guard isPlaying, !isPaused, !isTransitioning else { return }

        timerGeneration += 1
        let generation = timerGeneration
        let milliseconds = Int64(intervalSeconds * 1_000)

        timerTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(milliseconds))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.tick(generation: generation)
        }
    }

    private func stopTimer() {
        timerGeneration += 1
        timerTask?.cancel()
        timerTask = nil
    }

    private func tick(generation: Int) async {
        guard generation == timerGeneration else { return }
        await advanceAutomatically()
    }

    private func advanceAutomatically() async {
        guard isPlaying, !isPaused, !isTransitioning else { return }

        let tick = PerformanceLog.signposter.beginInterval("slideshow.tick")
        defer { PerformanceLog.signposter.endInterval("slideshow.tick", tick) }

        let candidates = SlideshowEngine.nextIndices(
            after: currentIndex,
            count: sequence.count,
            endBehavior: endBehavior
        )

        if let next = candidates.first(where: { canPlay(sequence[$0]) }) {
            show(index: next)
            return
        }

        switch endBehavior {
        case .nextCollection:
            await transitionToNextCollection()
        case .loop:
            stop(message: "再生できる画像がありません。")
        case .stop:
            stop()
        }
    }

    private func transitionToNextCollection() async {
        let transition = PerformanceLog.signposter.beginInterval("slideshow.transition")
        defer { PerformanceLog.signposter.endInterval("slideshow.transition", transition) }

        // コレクション以外の一覧や次が無い場合は、現在の順序を先頭から繰り返す。
        guard let onNextCollection else {
            restartFromStart()
            return
        }

        isTransitioning = true
        stopTimer()
        let source = await onNextCollection()

        guard isPlaying, !isPaused else {
            isTransitioning = false
            return
        }

        isTransitioning = false
        guard let source, !source.imageIDs.isEmpty else {
            restartFromStart()
            return
        }

        sequence = makeSequence(from: source.imageIDs, canShuffle: source.canShuffle)
        failedIDs.removeAll()
        isWaitingForVideo = false

        guard let first = firstPlayableIndex(startingAt: 0, allowWrap: true) else {
            stop(message: "再生できる画像がありません。")
            return
        }

        currentIndex = -1
        show(index: first)
        if let imageID = currentImageID, isDisplayed(imageID) {
            noteDisplayed(imageID: imageID)
        }
    }

    private func restartFromStart() {
        guard let first = firstPlayableIndex(startingAt: 0, allowWrap: true) else {
            stop(message: "再生できる画像がありません。")
            return
        }
        isWaitingForVideo = false
        show(index: first)
        if let imageID = currentImageID, isDisplayed(imageID) {
            noteDisplayed(imageID: imageID)
        }
    }

    private func show(index: Int) {
        if index == currentIndex {
            if mediaKind(sequence[index]) == .video {
                isWaitingForVideo = true
                beginDisplayMeasurement()
                onShow(sequence[index])
            } else if !isWaitingForVideo {
                scheduleTimer()
            }
        } else {
            isWaitingForVideo = false
            currentIndex = index
            beginDisplayMeasurement()
            onShow(sequence[index])
        }
    }

    // MARK: - Helpers

    private func makeSequence(from imageIDs: [Int64], canShuffle: Bool) -> [Int64] {
        if isShuffled, canShuffle {
            return shuffle.shuffled(imageIDs)
        }
        return imageIDs
    }

    private func beginDisplayMeasurement() {
        finishDisplayMeasurement()
        displayStart = .now
        displayInterval = PerformanceLog.signposter.beginInterval("slideshow.display")
    }

    private func finishDisplayMeasurement() {
        if let displayStart, PerformanceLog.isEnabled {
            let milliseconds = PerformanceLog.milliseconds(displayStart.duration(to: .now))
            PerformanceLog.logger.info("slideshow.display \(milliseconds, privacy: .public)ms")
        }
        displayStart = nil

        if let displayInterval {
            PerformanceLog.signposter.endInterval("slideshow.display", displayInterval)
            self.displayInterval = nil
        }
    }

    private func canPlay(_ imageID: Int64) -> Bool {
        !failedIDs.contains(imageID) && isPlayable(imageID)
    }

    private func firstPlayableIndex(startingAt index: Int, allowWrap: Bool) -> Int? {
        guard !sequence.isEmpty else { return nil }
        let count = sequence.count
        let start = min(max(index, 0), count - 1)

        var candidates = Array(start..<count)
        if allowWrap {
            candidates.append(contentsOf: 0..<start)
        }
        return candidates.first { canPlay(sequence[$0]) }
    }
}

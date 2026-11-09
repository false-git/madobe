import AVFoundation
import Foundation
import Observation

enum VideoPlaybackStatus: Equatable, Sendable {
    case idle
    case loading
    case ready
    case playing
    case paused
    case ended
    case failed(String)
}

/// ビューア内の動画1件を再生する。状態はビューアを開いている間だけ保持する。
@MainActor
@Observable
final class VideoPlaybackController {
    let player = AVPlayer()

    private(set) var status: VideoPlaybackStatus = .idle
    private(set) var currentTimeSeconds: Double = 0
    private(set) var durationSeconds: Double?
    private(set) var imageID: Int64?
    var isLoopEnabled = false
    var isMuted = false {
        didSet { player.isMuted = isMuted }
    }

    var onPlaybackEnded: ((Int64) -> Void)?

    @ObservationIgnored private var timeTask: Task<Void, Never>?
    @ObservationIgnored private var notificationTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var loadGeneration = 0

    init() {
        player.actionAtItemEnd = .pause
        player.isMuted = false
    }

    /// 動画を読み込む。成功したら自動再生する。失敗時は `.failed` にする。
    @discardableResult
    func load(
        url: URL,
        imageID: Int64,
        durationMS: Int64?,
        autoplay: Bool = true
    ) async -> Bool {
        let interval = PerformanceLog.signposter.beginInterval("video.load")
        defer { PerformanceLog.signposter.endInterval("video.load", interval) }

        stop()
        loadGeneration += 1
        let generation = loadGeneration

        self.imageID = imageID
        status = .loading
        currentTimeSeconds = 0
        durationSeconds = durationMS.map { Double($0) / 1_000 }

        do {
            let asset = AVURLAsset(url: url)
            let (isPlayable, assetDuration) = try await asset.load(.isPlayable, .duration)

            guard generation == loadGeneration else { return false }
            guard isPlayable else {
                status = .failed("この動画は再生できません。")
                return false
            }

            let seconds = assetDuration.seconds
            if seconds.isFinite, seconds > 0 {
                durationSeconds = seconds
            }

            let item = AVPlayerItem(asset: asset)
            player.replaceCurrentItem(with: item)
            player.isMuted = isMuted
            installNotifications(for: item)
            status = .ready

            if autoplay {
                play()
            } else {
                status = .paused
            }
            return true
        } catch is CancellationError {
            if generation == loadGeneration {
                status = .idle
            }
            return false
        } catch {
            if generation == loadGeneration {
                status = .failed(error.localizedDescription)
            }
            return false
        }
    }

    func play() {
        guard let item = player.currentItem else { return }
        if status == .ended {
            player.seek(to: .zero)
            currentTimeSeconds = 0
        }
        if item.status == .failed {
            status = .failed(item.error?.localizedDescription ?? "この動画は再生できません。")
            return
        }
        player.play()
        status = .playing
        startTimeUpdates()
    }

    func pause() {
        player.pause()
        if status == .playing {
            status = .paused
        }
        stopTimeUpdates()
    }

    func togglePlayPause() {
        switch status {
        case .playing:
            pause()
        case .ready, .paused, .ended:
            play()
        case .idle, .loading, .failed:
            break
        }
    }

    func seek(toSeconds seconds: Double) {
        guard let duration = durationSeconds, duration > 0 else { return }
        let interval = PerformanceLog.signposter.beginInterval("video.seek")
        defer { PerformanceLog.signposter.endInterval("video.seek", interval) }

        let target = min(max(seconds, 0), duration)
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        currentTimeSeconds = target
        if status == .ended, target < duration {
            status = .paused
        }
    }

    func seek(toFraction fraction: Double) {
        guard let duration = durationSeconds else { return }
        seek(toSeconds: duration * min(max(fraction, 0), 1))
    }

    func resetPreferences() {
        isLoopEnabled = false
        isMuted = false
    }

    func stop() {
        loadGeneration += 1
        stopTimeUpdates()
        removeNotifications()
        player.pause()
        player.replaceCurrentItem(with: nil)
        status = .idle
        currentTimeSeconds = 0
        durationSeconds = nil
        imageID = nil
    }

    // MARK: - Time

    private func startTimeUpdates() {
        stopTimeUpdates()
        timeTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                } catch {
                    return
                }
                guard let self else { return }
                self.updateCurrentTime()
            }
        }
    }

    private func stopTimeUpdates() {
        timeTask?.cancel()
        timeTask = nil
    }

    private func updateCurrentTime() {
        if let item = player.currentItem, item.status == .failed {
            handlePlaybackFailure(
                message: item.error?.localizedDescription ?? "この動画は再生できません。"
            )
            return
        }

        guard let duration = durationSeconds else {
            let seconds = player.currentTime().seconds
            if seconds.isFinite {
                currentTimeSeconds = max(0, seconds)
            }
            return
        }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        currentTimeSeconds = min(max(seconds, 0), duration)
    }

    // MARK: - Notifications

    private func installNotifications(for item: AVPlayerItem) {
        removeNotifications()

        let end = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleEnded()
            }
        }

        let failure = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]
                as? Error)?.localizedDescription
            Task { @MainActor in
                self?.handlePlaybackFailure(message: message)
            }
        }

        notificationTokens = [end, failure]
    }

    private func removeNotifications() {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
    }

    private func handleEnded() {
        guard let imageID else { return }

        if isLoopEnabled {
            player.seek(to: .zero)
            currentTimeSeconds = 0
            player.play()
            status = .playing
            startTimeUpdates()
            return
        }

        stopTimeUpdates()
        status = .ended
        currentTimeSeconds = durationSeconds ?? currentTimeSeconds
        onPlaybackEnded?(imageID)
    }

    private func handlePlaybackFailure(message: String?) {
        stopTimeUpdates()
        status = .failed(message ?? "この動画は再生できません。")
    }
}

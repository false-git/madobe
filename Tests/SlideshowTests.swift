import Foundation
import Testing
@testable import Madobe

@Suite("Slideshow engine")
struct SlideshowEngineTests {
    @Test("loops back to the start")
    func loops() {
        #expect(SlideshowEngine.nextIndices(
            after: 0,
            count: 3,
            endBehavior: .loop
        ) == [1, 2, 0])
        #expect(SlideshowEngine.nextIndices(
            after: 2,
            count: 3,
            endBehavior: .loop
        ) == [0, 1, 2])
    }

    @Test("stops at the end")
    func stops() {
        #expect(SlideshowEngine.nextIndices(
            after: 2,
            count: 3,
            endBehavior: .stop
        ) == [])
        #expect(SlideshowEngine.nextIndices(
            after: 2,
            count: 3,
            endBehavior: .nextCollection
        ) == [])
    }

    @Test("returns nothing for an empty list")
    func empty() {
        #expect(SlideshowEngine.nextIndices(
            after: 0,
            count: 0,
            endBehavior: .loop
        ) == [])
    }
}

@Suite("Slideshow settings")
struct SlideshowSettingsTests {
    @Test("clamps the interval")
    func clampsInterval() {
        #expect(SlideshowSettings.clampInterval(0) == 1)
        #expect(SlideshowSettings.clampInterval(1) == 1)
        #expect(SlideshowSettings.clampInterval(3) == 3)
        #expect(SlideshowSettings.clampInterval(30) == 30)
        #expect(SlideshowSettings.clampInterval(31) == 30)
    }

    @Test("loads defaults and falls back for invalid values")
    func loadsAndFallsBack() throws {
        let suiteName = "madobe-slideshow-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(SlideshowSettings.load(from: defaults) == .default)

        defaults.set(0.0, forKey: AppSettings.slideshowIntervalSecondsKey)
        defaults.set("bogus", forKey: AppSettings.slideshowEndBehaviorKey)
        let fallback = SlideshowSettings.load(from: defaults)
        #expect(fallback.intervalSeconds == 3)
        #expect(fallback.endBehavior == .loop)
        #expect(fallback.isShuffled == false)

        defaults.set(31.0, forKey: AppSettings.slideshowIntervalSecondsKey)
        #expect(SlideshowSettings.load(from: defaults).intervalSeconds == 30)
    }

    @Test("round-trips a configuration")
    func roundTrips() throws {
        let suiteName = "madobe-slideshow-roundtrip-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let configuration = SlideshowConfiguration(
            intervalSeconds: 7,
            endBehavior: .nextCollection,
            isShuffled: true
        )
        SlideshowSettings.save(configuration, to: defaults)
        #expect(SlideshowSettings.load(from: defaults) == configuration)
    }
}

@Suite("Slideshow controller")
@MainActor
struct SlideshowControllerTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "madobe-slideshow-controller-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    @Test("starts at the current image and pauses/resumes")
    func startsPausesResumes() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        var shown: [Int64] = []
        controller.start(
            imageIDs: [1, 2, 3],
            startingAt: 2,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { shown.append($0) }
        )

        #expect(controller.isPlaying)
        #expect(controller.isPaused == false)
        #expect(controller.sequence == [1, 2, 3])
        #expect(shown == [2])
        #expect(controller.currentImageID == 2)

        controller.pause()
        #expect(controller.isPlaying == false)
        #expect(controller.isPaused)

        controller.resume()
        #expect(controller.isPlaying)
        #expect(controller.isPaused == false)

        controller.stop()
        #expect(controller.isActive == false)
        #expect(controller.sequence.isEmpty)
    }

    @Test("skips an image that failed to display")
    func skipsFailedImage() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        var shown: [Int64] = []
        controller.start(
            imageIDs: [1, 2, 3],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { shown.append($0) }
        )

        await controller.noteDisplayFailed(imageID: 1)
        #expect(shown == [1, 2])
        #expect(controller.currentImageID == 2)
        controller.stop()
    }

    @Test("stops when the only image cannot be displayed")
    func stopsWhenUnplayable() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        controller.setEndBehavior(.stop)
        controller.start(
            imageIDs: [1],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { _ in }
        )

        await controller.noteDisplayFailed(imageID: 1)
        #expect(controller.isActive == false)
        controller.stop()
    }

    @Test("advances automatically after the interval")
    func advancesOnTimer() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        controller.setIntervalSeconds(1)

        var shown: [Int64] = []
        controller.start(
            imageIDs: [1, 2],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { shown.append($0) }
        )
        controller.noteDisplayed(imageID: 1)

        try await Task.sleep(for: .milliseconds(1_200))
        #expect(shown == [1, 2])
        controller.stop()
    }

    @Test("switches to the next collection at the end")
    func switchesCollection() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        SlideshowSettings.save(
            SlideshowConfiguration(
                intervalSeconds: 3,
                endBehavior: .nextCollection,
                isShuffled: false
            ),
            to: defaults
        )

        let controller = SlideshowController(defaults: defaults)
        var shown: [Int64] = []
        controller.start(
            imageIDs: [1],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { shown.append($0) },
            onNextCollection: {
                SlideshowSequenceSource(imageIDs: [4, 5], canShuffle: false)
            }
        )

        await controller.noteDisplayFailed(imageID: 1)
        #expect(shown == [1, 4])
        #expect(controller.sequence == [4, 5])
        #expect(controller.isPlaying)
        controller.stop()
    }

    @Test("uses a fixed shuffle and keeps the starting image")
    func shuffles() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        controller.setShuffled(true)

        controller.start(
            imageIDs: [1, 2, 3, 4, 5],
            startingAt: 3,
            canShuffle: true,
            isPlayable: { _ in true },
            onShow: { _ in }
        )
        #expect(controller.sequence.sorted() == [1, 2, 3, 4, 5])
        #expect(controller.currentImageID == 3)
        controller.stop()

        controller.start(
            imageIDs: [1, 2, 3],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { _ in }
        )
        #expect(controller.sequence == [1, 2, 3])
        controller.stop()
    }

    @Test("waits for a video to finish instead of using the interval")
    func waitsForVideo() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        controller.setIntervalSeconds(1)

        var shown: [Int64] = []
        controller.start(
            imageIDs: [1, 2],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { shown.append($0) },
            mediaKind: { _ in .video },
            videoDurationMS: { _ in 1_000 }
        )

        controller.noteDisplayed(imageID: 1)
        #expect(controller.isWaitingForVideo)

        try await Task.sleep(for: .milliseconds(1_200))
        #expect(shown == [1])

        await controller.noteVideoFinished(imageID: 1)
        #expect(shown == [1, 2])
        #expect(controller.isWaitingForVideo == false)
        controller.stop()
    }

    @Test("video without a duration falls back to the interval")
    func videoWithoutDurationUsesTimer() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        controller.setIntervalSeconds(1)

        var shown: [Int64] = []
        controller.start(
            imageIDs: [1, 2],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { shown.append($0) },
            mediaKind: { _ in .video },
            videoDurationMS: { _ in nil }
        )

        controller.noteDisplayed(imageID: 1)
        #expect(controller.isWaitingForVideo == false)

        try await Task.sleep(for: .milliseconds(1_200))
        #expect(shown == [1, 2])
        controller.stop()
    }

    @Test("pause and resume keep waiting for video completion")
    func pauseResumeVideo() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        controller.setIntervalSeconds(1)

        var shown: [Int64] = []
        controller.start(
            imageIDs: [1, 2],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { shown.append($0) },
            mediaKind: { _ in .video },
            videoDurationMS: { _ in 1_000 }
        )

        controller.noteDisplayed(imageID: 1)
        controller.pause()
        await controller.noteVideoFinished(imageID: 1)
        #expect(shown == [1])
        controller.resume()

        try await Task.sleep(for: .milliseconds(1_200))
        #expect(shown == [1])
        #expect(controller.isWaitingForVideo)

        await controller.noteVideoFinished(imageID: 1)
        #expect(shown == [1, 2])
        controller.stop()
    }

    @Test("a single video loops by replaying the same item")
    func singleVideoReplays() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        controller.setEndBehavior(.loop)

        var shown: [Int64] = []
        controller.start(
            imageIDs: [1],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { shown.append($0) },
            mediaKind: { _ in .video },
            videoDurationMS: { _ in 1_000 }
        )

        controller.noteDisplayed(imageID: 1)
        await controller.noteVideoFinished(imageID: 1)

        #expect(shown == [1, 1])
        #expect(controller.isWaitingForVideo)
        controller.stop()
    }
}

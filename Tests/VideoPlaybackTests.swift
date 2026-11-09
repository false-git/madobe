import Foundation
import Testing
@testable import Madobe

@MainActor
@Suite("Video playback")
struct VideoPlaybackTests {
    @Test("defaults loop on and reset restores it")
    func defaultsLoopOn() {
        let controller = VideoPlaybackController()
        #expect(controller.isLoopEnabled)
        #expect(controller.isMuted == false)

        controller.isLoopEnabled = false
        controller.isMuted = true
        controller.resetPreferences()

        #expect(controller.isLoopEnabled)
        #expect(controller.isMuted == false)
    }

    @Test("loads a video, autoplays, seeks, and stops")
    func loadsSeeksAndStops() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-video-playback-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let videoURL = directory.appending(path: "clip.mp4")
        try await TestVideoFactory.writeMP4(at: videoURL, durationSeconds: 1.0)

        let controller = VideoPlaybackController()
        let loaded = await controller.load(
            url: videoURL,
            imageID: 42,
            durationMS: 1_000,
            autoplay: true
        )

        #expect(loaded)
        #expect(controller.imageID == 42)
        #expect(controller.status == .playing)
        #expect((controller.durationSeconds ?? 0) > 0.8)
        #expect(controller.isMuted == false)
        #expect(controller.player.isMuted == false)

        controller.seek(toSeconds: 0.4)
        #expect(abs(controller.currentTimeSeconds - 0.4) < 0.001)

        controller.pause()
        #expect(controller.status == .paused)
        controller.isMuted = true
        #expect(controller.player.isMuted)

        controller.stop()
        #expect(controller.status == .idle)
        #expect(controller.imageID == nil)
        #expect(controller.currentTimeSeconds == 0)
    }

    @Test("reports the end of playback")
    func reportsEnd() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-video-end-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let videoURL = directory.appending(path: "clip.mp4")
        try await TestVideoFactory.writeMP4(at: videoURL, durationSeconds: 0.3)

        let controller = VideoPlaybackController()
        controller.isLoopEnabled = false
        let box = EndedIDBox()
        controller.onPlaybackEnded = { box.value = $0 }

        let loaded = await controller.load(
            url: videoURL,
            imageID: 7,
            durationMS: 300,
            autoplay: true
        )
        #expect(loaded)

        let ended = await waitUntil {
            if case .ended = controller.status { return true }
            return false
        }
        #expect(ended)
        #expect(box.value == 7)
    }

    @Test("keeps playing at the end when looping is enabled")
    func loopsAtEnd() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-video-loop-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let videoURL = directory.appending(path: "clip.mp4")
        try await TestVideoFactory.writeMP4(at: videoURL, durationSeconds: 0.3)

        let controller = VideoPlaybackController()
        controller.isLoopEnabled = true

        let loaded = await controller.load(
            url: videoURL,
            imageID: 9,
            durationMS: 300,
            autoplay: true
        )
        #expect(loaded)

        try await Task.sleep(for: .milliseconds(700))
        #expect(controller.status == .playing)
        #expect(controller.currentTimeSeconds < 0.3)
    }

    @Test("failed load reports an error")
    func failedLoad() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-video-failed-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let videoURL = directory.appending(path: "broken.mp4")
        try Data("not a video".utf8).write(to: videoURL)

        let controller = VideoPlaybackController()
        let loaded = await controller.load(
            url: videoURL,
            imageID: 1,
            durationMS: nil,
            autoplay: true
        )

        #expect(!loaded)
        if case .failed = controller.status {
            // expected
        } else {
            Issue.record("失敗状態になっていません: \(controller.status)")
        }
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)

        while clock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }
}

@MainActor
private final class EndedIDBox {
    var value: Int64?
}

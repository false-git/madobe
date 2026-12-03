import Foundation
import Testing
@testable import Madobe

@Suite("Slideshow cache clearing")
@MainActor
struct SlideshowCacheTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "madobe-slideshow-cache-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    @Test("does not notify on pause or resume")
    func pauseDoesNotNotify() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        var stopCount = 0
        controller.start(
            imageIDs: [1, 2, 3],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { _ in },
            onStop: { stopCount += 1 }
        )

        controller.pause()
        #expect(stopCount == 0)
        controller.resume()
        #expect(stopCount == 0)

        controller.stop()
        #expect(stopCount == 1)

        // 二度目のstopは非アクティブなので通知しない。
        controller.stop()
        #expect(stopCount == 1)
    }

    @Test("does not notify for the restart path")
    func restartDoesNotNotify() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SlideshowController(defaults: defaults)
        var stopCount = 0
        controller.start(
            imageIDs: [1, 2, 3],
            startingAt: 1,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { _ in },
            onStop: { stopCount += 1 }
        )

        controller.stop(notify: false)
        #expect(stopCount == 0)
        #expect(controller.isActive == false)

        controller.start(
            imageIDs: [1, 2, 3],
            startingAt: 2,
            canShuffle: false,
            isPlayable: { _ in true },
            onShow: { _ in },
            onStop: { stopCount += 1 }
        )
        #expect(stopCount == 0)

        controller.stop()
        #expect(stopCount == 1)
    }
}

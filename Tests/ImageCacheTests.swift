import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Madobe

@Suite("Image cache limits and clearing")
struct ImageCacheTests {
    private func makeCache(
        totalCostLimit: Int = 256 * 1024 * 1024,
        countLimit: Int = 96
    ) -> ImageCache {
        ImageCache(totalCostLimit: totalCostLimit, countLimit: countLimit)
    }

    private func makeImage(
        directory: URL,
        name: String,
        width: Int = 64,
        height: Int = 64
    ) throws -> (URL, ImageRequest) {
        let url = directory.appending(path: "\(name).png")
        try TestImageFactory.writePNG(at: url, width: width, height: height)
        return (
            url,
            ImageRequest(
                identity: name,
                sourceURL: url,
                pixelSize: CGSize(width: width, height: height)
            )
        )
    }

    @Test("uses the M9 display cache limits")
    func defaultLimits() async {
        let cache = makeCache()
        let limits = await cache.limits
        #expect(limits.totalCostLimit == 256 * 1024 * 1024)
        #expect(limits.countLimit == 96)
    }

    @Test("writes through to the cache and reuses the decoded image")
    func insertsAndReuses() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-image-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let cache = makeCache()
        let (_, request) = try makeImage(directory: directory, name: "reuse")
        let first = await cache.image(
            for: request,
            displaySize: CGSize(width: 64, height: 64),
            scale: 1,
            mode: .fit
        )
        #expect(first != nil)
        let afterFirst = await cache.debugStats
        #expect(afterFirst.insertions == 1)
        #expect(afterFirst.trackedCount == 1)
        #expect(afterFirst.trackedCost > 0)

        let second = await cache.image(
            for: request,
            displaySize: CGSize(width: 64, height: 64),
            scale: 1,
            mode: .fit
        )
        #expect(second != nil)
        #expect(await cache.debugStats.insertions == 1)
    }

    @Test("honors countLimit")
    func countLimit() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-image-cache-count-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let cache = makeCache(countLimit: 1)
        let (_, first) = try makeImage(directory: directory, name: "count-a")
        let (_, second) = try makeImage(directory: directory, name: "count-b")

        _ = await cache.image(
            for: first,
            displaySize: CGSize(width: 64, height: 64),
            scale: 1,
            mode: .fit
        )
        _ = await cache.image(
            for: second,
            displaySize: CGSize(width: 64, height: 64),
            scale: 1,
            mode: .fit
        )

        let firstCached = await cache.cachedImage(forKey: "count-a_128")
        let secondCached = await cache.cachedImage(forKey: "count-b_128")
        #expect((firstCached != nil ? 1 : 0) + (secondCached != nil ? 1 : 0) <= 1)
    }

    @Test("clears the cache and records the reason")
    func clears() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-image-cache-clear-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let cache = makeCache()
        let (_, request) = try makeImage(directory: directory, name: "clear")
        _ = await cache.image(
            for: request,
            displaySize: CGSize(width: 64, height: 64),
            scale: 1,
            mode: .fit
        )
        #expect(await cache.debugStats.trackedCount == 1)

        await cache.removeAll(reason: .viewerClose)

        let stats = await cache.debugStats
        #expect(stats.trackedCount == 0)
        #expect(stats.trackedCost == 0)
        #expect(stats.clears == 1)
        #expect(await cache.cachedImage(forKey: "clear_128") == nil)
    }
}

@Suite("Window close observer")
@MainActor
struct WindowCloseObserverTests {
    @Test("notifies only on a real window close notification")
    func notifiesOnClose() async {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let view = WindowCloseObserverView(frame: .zero)
        window.contentView = view

        var closeCount = 0
        view.onClose = { closeCount += 1 }
        view.attachToWindowIfNeeded()

        NotificationCenter.default.post(
            name: NSWindow.willCloseNotification,
            object: window
        )
        await Task.yield()
        #expect(closeCount == 1)

        view.onClose = nil
        view.detach()
        window.close()
    }
}

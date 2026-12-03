import CoreGraphics
import Foundation
import Testing
@testable import Madobe

private final class SlowDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private let delayMicroseconds: useconds_t
    private let image: DecodedImage
    private var callCount = 0
    private var started = false

    init(delayMicroseconds: useconds_t = 150_000) {
        self.delayMicroseconds = delayMicroseconds
        self.image = Self.makeImage()
    }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return callCount
    }

    var hasStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    func decode(url: URL, maxPixelSize: Int?) -> DecodedImage? {
        lock.lock()
        callCount += 1
        started = true
        lock.unlock()
        usleep(delayMicroseconds)
        return image
    }

    private static func makeImage() -> DecodedImage {
        let context = CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 16 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        return DecodedImage(cgImage: context.makeImage()!)
    }
}

@Suite("Image cache cancellation")
struct ImageCacheCancellationTests {
    private let request = ImageRequest(
        identity: "cancel-test",
        sourceURL: URL(fileURLWithPath: "/tmp/does-not-need-to-exist.png"),
        pixelSize: CGSize(width: 1024, height: 1024)
    )

    private func makeCache(decoder: SlowDecoder) -> ImageCache {
        ImageCache(
            totalCostLimit: 256 * 1024 * 1024,
            countLimit: 96,
            decoder: { url, maxPixelSize in
                decoder.decode(url: url, maxPixelSize: maxPixelSize)
            }
        )
    }

    private func load(_ cache: ImageCache) async -> DecodedImage? {
        await cache.image(
            for: request,
            displaySize: CGSize(width: 1024, height: 1024),
            scale: 1,
            mode: .fit
        )
    }

    private func waitForStart(_ decoder: SlowDecoder) async throws {
        for _ in 0..<100 {
            if decoder.hasStarted { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("decoder did not start")
    }

    private func waitForStats(
        _ cache: ImageCache,
        where predicate: @escaping (ImageCacheDebugStats) -> Bool
    ) async throws {
        for _ in 0..<100 {
            let stats = await cache.debugStats
            if predicate(stats) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("cache stats did not reach the expected state")
    }

    @Test("does not cache a display decode that was cancelled")
    func cancelledDisplayIsNotCached() async throws {
        let decoder = SlowDecoder()
        let cache = makeCache(decoder: decoder)

        let task = Task { await load(cache) }
        try await waitForStart(decoder)
        task.cancel()
        _ = await task.value
        try await waitForStats(cache) { $0.cancelled > 0 }

        let stats = await cache.debugStats
        #expect(stats.trackedCount == 0)
        #expect(stats.insertions == 0)
        #expect(stats.cancelled == 1)
        #expect(decoder.calls == 1)
    }

    @Test("does not cache a prefetch that was cancelled")
    func cancelledPrefetchIsNotCached() async throws {
        let decoder = SlowDecoder()
        let cache = makeCache(decoder: decoder)

        let task = Task {
            await cache.prefetch(
                [request],
                displaySize: CGSize(width: 1024, height: 1024),
                scale: 1,
                mode: .fit
            )
        }
        try await waitForStart(decoder)
        task.cancel()
        _ = await task.value
        try await waitForStats(cache) { $0.cancelled > 0 }

        let stats = await cache.debugStats
        #expect(stats.trackedCount == 0)
        #expect(stats.insertions == 0)
        #expect(stats.cancelled == 1)
    }

    @Test("keeps a shared decode alive while another waiter remains")
    func sharedInFlightSurvivesOneCancellation() async throws {
        let decoder = SlowDecoder()
        let cache = makeCache(decoder: decoder)

        let first = Task { await load(cache) }
        try await waitForStart(decoder)
        let second = Task { await load(cache) }

        // 2人目の待ち手がinFlightへ参加するのを待つ。
        try await Task.sleep(for: .milliseconds(20))
        first.cancel()
        _ = await first.value
        let secondImage = await second.value
        try await waitForStats(cache) { $0.insertions > 0 }

        #expect(secondImage != nil)
        #expect(decoder.calls == 1)
        let stats = await cache.debugStats
        #expect(stats.trackedCount == 1)
        #expect(stats.insertions == 1)
        #expect(stats.cancelled == 0)
    }

    @Test("does not insert an in-flight result after removeAll")
    func removeAllDiscardsInFlight() async throws {
        let decoder = SlowDecoder()
        let cache = makeCache(decoder: decoder)

        let task = Task { await load(cache) }
        try await waitForStart(decoder)
        await cache.removeAll(reason: .viewerClose)
        _ = await task.value
        try await waitForStats(cache) { $0.cancelled > 0 }

        let stats = await cache.debugStats
        #expect(stats.trackedCount == 0)
        #expect(stats.insertions == 0)
        #expect(stats.clears == 1)
    }

    @Test("logs a miss after a cancelled decode and re-decodes on demand")
    func cancelledThenReloaded() async throws {
        let decoder = SlowDecoder(delayMicroseconds: 50_000)
        let cache = makeCache(decoder: decoder)

        let task = Task { await load(cache) }
        try await waitForStart(decoder)
        task.cancel()
        _ = await task.value
        try await waitForStats(cache) { $0.cancelled > 0 }

        let reloaded = await load(cache)
        #expect(reloaded != nil)
        #expect(decoder.calls == 2)
        #expect(await cache.debugStats.insertions == 1)
    }
}

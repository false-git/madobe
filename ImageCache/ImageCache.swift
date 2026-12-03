import CoreGraphics
import Foundation

/// 表示用デコードの要求。同一性は内容ハッシュ、デコードにはsource URLを使う。
struct ImageRequest: Sendable, Equatable {
    let identity: String
    let sourceURL: URL?
    let pixelSize: CGSize
    /// 自由ズーム中の倍率。nil のときは表示モードで解像度を決める。
    var zoomScale: CGFloat? = nil
}

enum ImageCacheRequestReason: String, Sendable {
    case display
    case prefetch
}

enum ImageCacheClearReason: String, Sendable {
    case purge
    case viewerClose
    case slideshowStop
}

struct ImageCacheLimits: Sendable, Equatable {
    let totalCostLimit: Int
    let countLimit: Int
}

/// NSCacheの現在値を直接読むAPIはないため、アプリ側で追跡した近似値。
/// evictionは反映されないので、ログとテスト用の目安として扱う。
struct ImageCacheDebugStats: Sendable, Equatable {
    let trackedCount: Int
    let trackedCost: Int
    let insertions: Int
    let clears: Int
    let cancelled: Int
}

/// 表示用デコード画像のメモリキャッシュと先読みの窓口（SPEC §8.2）。
/// 同じキーの同時リクエストは1つのデコードに集約する。
actor ImageCache {
    typealias DecodeOperation = @Sendable (_ url: URL, _ maxPixelSize: Int?) -> DecodedImage?

    static let shared = ImageCache()

    /// デコード結果をキャッシュしてよいかを、待ち手全員のキャンセルと
    /// キャッシュ全消去の世代で判断する。
    private final class DecodeToken: @unchecked Sendable {
        private let lock = NSLock()
        private var abandoned = false

        func markAbandoned() {
            lock.lock()
            abandoned = true
            lock.unlock()
        }

        var isAbandoned: Bool {
            lock.lock()
            defer { lock.unlock() }
            return abandoned
        }
    }

    /// 1回の呼び出しを表す。キャンセルハンドラと通常完了の両方から
    /// 呼ばれても待ち手を二重に減らさないためのフラグを持つ。
    private final class Waiter: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false

        func finish() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return false }
            finished = true
            return true
        }
    }

    private final class InFlightEntry: @unchecked Sendable {
        let task: Task<DecodedImage?, Never>
        let token: DecodeToken
        var waiters: Int

        init(task: Task<DecodedImage?, Never>, token: DecodeToken) {
            self.task = task
            self.token = token
            self.waiters = 0
        }
    }

    private let memory = NSCache<NSString, DecodedImage>()
    private let decoder: DecodeOperation
    private var inFlight: [String: InFlightEntry] = [:]
    private var cacheGeneration = 0

    // NSCacheは件数・コストを公開しないため、ログ・テスト用に追跡する。
    private var trackedCosts: [String: Int] = [:]
    private var insertionCount = 0
    private var clearCount = 0
    private var cancelledCount = 0

    init(
        totalCostLimit: Int = AppSettings.imageMemoryCacheLimitBytes,
        countLimit: Int = AppSettings.imageMemoryCacheCountLimit,
        decoder: @escaping DecodeOperation = ImageCache.defaultDecode
    ) {
        self.decoder = decoder
        memory.totalCostLimit = totalCostLimit
        memory.countLimit = countLimit
    }

    var limits: ImageCacheLimits {
        ImageCacheLimits(
            totalCostLimit: memory.totalCostLimit,
            countLimit: memory.countLimit
        )
    }

    var debugStats: ImageCacheDebugStats {
        ImageCacheDebugStats(
            trackedCount: trackedCosts.count,
            trackedCost: trackedCosts.values.reduce(0, +),
            insertions: insertionCount,
            clears: clearCount,
            cancelled: cancelledCount
        )
    }

    /// テスト用。本番コードからは参照しない。
    func cachedImage(forKey key: String) -> DecodedImage? {
        memory.object(forKey: key as NSString)
    }

    /// 表示先サイズに合った解像度でデコードする。`displaySize` はポイント単位。
    /// メモリキャッシュにあれば、source URLがなくても返す（オフライン時の再表示用）。
    func image(
        for request: ImageRequest,
        displaySize: CGSize,
        scale: CGFloat,
        mode: ImageDisplayMode,
        priority: TaskPriority = .userInitiated,
        reason: ImageCacheRequestReason = .display
    ) async -> DecodedImage? {
        guard request.pixelSize.width > 0, request.pixelSize.height > 0 else {
            return nil
        }
        if request.zoomScale == nil {
            guard displaySize.width > 0, displaySize.height > 0 else {
                return nil
            }
        }

        let maxPixelSize = Self.maxPixelSize(
            imagePixelSize: request.pixelSize,
            displaySize: displaySize,
            scale: scale,
            mode: mode,
            zoomScale: request.zoomScale
        )
        let key: String
        if let zoomScale = request.zoomScale, zoomScale < 1 {
            key = maxPixelSize.map { "\(request.identity)_zoom_\($0)" }
                ?? "\(request.identity)_full"
        } else {
            key = maxPixelSize.map { "\(request.identity)_\($0)" }
                ?? "\(request.identity)_full"
        }

        if let cached = memory.object(forKey: key as NSString) {
            return cached
        }

        let generation = cacheGeneration
        let entry: InFlightEntry
        if let existing = inFlight[key] {
            entry = existing
        } else {
            guard let sourceURL = request.sourceURL else {
                return nil
            }
            let token = DecodeToken()
            let decoder = self.decoder
            let task = Task.detached(priority: priority) { [weak self] () -> DecodedImage? in
                let decoded: DecodedImage?
                if let maxPixelSize {
                    decoded = decoder(sourceURL, maxPixelSize)
                } else {
                    decoded = decoder(sourceURL, nil)
                }
                guard let decoded else { return nil }
                await self?.store(
                    decoded,
                    key: key,
                    generation: generation,
                    token: token,
                    reason: reason
                )
                return decoded
            }
            entry = InFlightEntry(task: task, token: token)
            inFlight[key] = entry
        }

        let waiter = Waiter()
        entry.waiters += 1
        return await withTaskCancellationHandler {
            let decoded = await entry.task.value
            if waiter.finish() {
                self.releaseWaiter(key: key, entry: entry)
            }
            return decoded
        } onCancel: { [weak self] in
            if waiter.finish() {
                Task { [weak self] in
                    await self?.releaseWaiter(key: key, entry: entry)
                }
            }
        }
    }

    /// 先読み。表示中画像より低い優先度で、複数枚を並列にデコードする。
    func prefetch(
        _ requests: [ImageRequest],
        displaySize: CGSize,
        scale: CGFloat,
        mode: ImageDisplayMode
    ) async {
        guard !requests.isEmpty, !Task.isCancelled else { return }
        await withTaskGroup(of: Void.self) { group in
            for request in requests {
                group.addTask {
                    _ = await self.image(
                        for: request,
                        displaySize: displaySize,
                        scale: scale,
                        mode: mode,
                        priority: .utility,
                        reason: .prefetch
                    )
                }
            }
        }
    }

    /// パージ後の古いデコード結果を残さないため、メモリキャッシュを全消去する。
    /// ビューア終了時・スライドショー終了時にも呼ぶ（M9-1）。
    func removeAll(reason: ImageCacheClearReason = .purge) {
        cacheGeneration += 1
        for entry in inFlight.values {
            entry.token.markAbandoned()
        }
        inFlight.removeAll()

        let trackedCount = trackedCosts.count
        let trackedCost = trackedCosts.values.reduce(0, +)
        memory.removeAllObjects()
        trackedCosts.removeAll()
        clearCount += 1

        if PerformanceLog.isEnabled {
            PerformanceLog.logger.info(
                "image.cache.clear reason=\(reason.rawValue, privacy: .public) tracked=\(trackedCount, privacy: .public) cost=\(trackedCost, privacy: .public)"
            )
        }
    }

    private func store(
        _ decoded: DecodedImage,
        key: String,
        generation: Int,
        token: DecodeToken,
        reason: ImageCacheRequestReason
    ) {
        guard generation == cacheGeneration, !token.isAbandoned else {
            cancelledCount += 1
            if PerformanceLog.isEnabled {
                PerformanceLog.logger.info(
                    "image.cache.cancelled key=\(key, privacy: .public) reason=\(reason.rawValue, privacy: .public)"
                )
            }
            return
        }

        memory.setObject(decoded, forKey: key as NSString, cost: decoded.byteCost)
        trackedCosts[key] = decoded.byteCost
        insertionCount += 1

        if PerformanceLog.isEnabled {
            PerformanceLog.logger.info(
                "image.cache.insert key=\(key, privacy: .public) cost=\(decoded.byteCost, privacy: .public) reason=\(reason.rawValue, privacy: .public)"
            )
        }
    }

    private func releaseWaiter(key: String, entry: InFlightEntry) {
        guard entry.waiters > 0 else { return }
        entry.waiters -= 1
        guard entry.waiters == 0 else { return }

        if inFlight[key] === entry {
            inFlight[key] = nil
        }
        // 待ち手が全員消えたら、まだ完了していないデコード結果は破棄する。
        entry.token.markAbandoned()
    }

    private static func defaultDecode(url: URL, maxPixelSize: Int?) -> DecodedImage? {
        if let maxPixelSize {
            ImageDecoder.downsample(url: url, maxPixelSize: maxPixelSize)
        } else {
            ImageDecoder.fullDecode(url: url)
        }
    }

    /// 表示モードまたは自由ズームの倍率から、画面に出る解像度を超えない
    /// 最大ピクセル長を求める。100%以上はフルデコード（nil）にする。
    static func maxPixelSize(
        imagePixelSize: CGSize,
        displaySize: CGSize,
        scale: CGFloat,
        mode: ImageDisplayMode,
        zoomScale: CGFloat? = nil
    ) -> Int? {
        let originalMax = max(imagePixelSize.width, imagePixelSize.height)
        guard originalMax > 0 else { return nil }

        let needed: CGFloat
        if let zoomScale {
            guard zoomScale < 1 else { return nil }
            needed = originalMax * zoomScale
        } else {
            guard mode != .actualSize else { return nil }

            let displayPixels = CGSize(
                width: displaySize.width * scale,
                height: displaySize.height * scale
            )
            guard displayPixels.width > 0, displayPixels.height > 0 else {
                return nil
            }

            let factor: CGFloat
            switch mode {
            case .fit:
                factor = min(
                    displayPixels.width / imagePixelSize.width,
                    displayPixels.height / imagePixelSize.height
                )
            case .width:
                factor = displayPixels.width / imagePixelSize.width
            case .actualSize:
                return nil
            }
            needed = min(originalMax * factor, originalMax)
        }

        guard needed > 1 else { return nil }

        // リサイズ中のキャッシュ揺れを抑えるため128px単位に切り上げる。
        let quantum: CGFloat = 128
        return max(Int(quantum), Int((needed / quantum).rounded(.up)) * Int(quantum))
    }
}

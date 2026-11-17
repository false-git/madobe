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

/// 表示用デコード画像のメモリキャッシュと先読みの窓口（SPEC §8.2）。
/// 同じキーの同時リクエストは1つのデコードに集約する。
actor ImageCache {
    static let shared = ImageCache()

    private let memory = NSCache<NSString, DecodedImage>()
    private var inFlight: [String: Task<DecodedImage?, Never>] = [:]

    private init() {
        memory.totalCostLimit = AppSettings.imageMemoryCacheLimitBytes
    }

    /// 表示先サイズに合った解像度でデコードする。`displaySize` はポイント単位。
    /// メモリキャッシュにあれば、source URLがなくても返す（オフライン時の再表示用）。
    func image(
        for request: ImageRequest,
        displaySize: CGSize,
        scale: CGFloat,
        mode: ImageDisplayMode,
        priority: TaskPriority = .userInitiated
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
        if let existing = inFlight[key] {
            return await existing.value
        }

        guard let sourceURL = request.sourceURL else {
            return nil
        }

        let task = Task.detached(priority: priority) { () -> DecodedImage? in
            if let maxPixelSize {
                ImageDecoder.downsample(url: sourceURL, maxPixelSize: maxPixelSize)
            } else {
                ImageDecoder.fullDecode(url: sourceURL)
            }
        }
        inFlight[key] = task

        let decoded = await task.value
        inFlight[key] = nil

        if let decoded {
            memory.setObject(decoded, forKey: key as NSString, cost: decoded.byteCost)
        }
        return decoded
    }

    /// 先読み。表示中画像より低い優先度で、複数枚を並列にデコードする。
    func prefetch(
        _ requests: [ImageRequest],
        displaySize: CGSize,
        scale: CGFloat,
        mode: ImageDisplayMode
    ) async {
        await withTaskGroup(of: Void.self) { group in
            for request in requests {
                group.addTask {
                    _ = await self.image(
                        for: request,
                        displaySize: displaySize,
                        scale: scale,
                        mode: mode,
                        priority: .utility
                    )
                }
            }
        }
    }

    /// パージ後の古いデコード結果を残さないため、メモリキャッシュを全消去する。
    func removeAll() {
        memory.removeAllObjects()
        inFlight.removeAll()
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

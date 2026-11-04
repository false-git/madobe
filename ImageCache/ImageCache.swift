import CoreGraphics
import Foundation

/// 表示用デコード画像のメモリキャッシュと先読みの窓口（SPEC §8.2）。
/// 同じキーの同時リクエストは1つのデコードに集約する。
actor ImageCache {
    static let shared = ImageCache()

    private let memory = NSCache<NSString, DecodedImage>()
    private var pixelSizes: [String: CGSize] = [:]
    private var inFlight: [String: Task<DecodedImage?, Never>] = [:]

    private init() {
        memory.totalCostLimit = AppSettings.imageMemoryCacheLimitBytes
    }

    /// 表示先サイズに合った解像度でデコードする。`displaySize` はポイント単位。
    func image(
        for url: URL,
        displaySize: CGSize,
        scale: CGFloat,
        mode: ImageDisplayMode,
        priority: TaskPriority = .userInitiated
    ) async -> DecodedImage? {
        guard displaySize.width > 0, displaySize.height > 0,
              let fingerprint = FileFingerprint.make(for: url),
              let imagePixelSize = await pixelSize(for: url, fingerprint: fingerprint) else {
            return nil
        }

        let maxPixelSize = Self.maxPixelSize(
            imagePixelSize: imagePixelSize,
            displaySize: displaySize,
            scale: scale,
            mode: mode
        )
        let key = maxPixelSize.map { "\(fingerprint)_\($0)" } ?? "\(fingerprint)_full"

        if let cached = memory.object(forKey: key as NSString) {
            return cached
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let task = Task.detached(priority: priority) { () -> DecodedImage? in
            if let maxPixelSize {
                ImageDecoder.downsample(url: url, maxPixelSize: maxPixelSize)
            } else {
                ImageDecoder.fullDecode(url: url)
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
        _ urls: [URL],
        displaySize: CGSize,
        scale: CGFloat,
        mode: ImageDisplayMode
    ) async {
        await withTaskGroup(of: Void.self) { group in
            for url in urls {
                group.addTask {
                    _ = await self.image(
                        for: url,
                        displaySize: displaySize,
                        scale: scale,
                        mode: mode,
                        priority: .utility
                    )
                }
            }
        }
    }

    private func pixelSize(for url: URL, fingerprint: String) async -> CGSize? {
        if let cached = pixelSizes[fingerprint] {
            return cached
        }

        let size = await Task.detached(priority: .utility) {
            ImageDecoder.pixelSize(for: url)
        }.value

        if let size {
            if pixelSizes.count > 5_000 {
                pixelSizes.removeAll(keepingCapacity: true)
            }
            pixelSizes[fingerprint] = size
        }
        return size
    }

    /// 表示モードごとに、画面に出る解像度を超えない最大ピクセル長を求める。
    private static func maxPixelSize(
        imagePixelSize: CGSize,
        displaySize: CGSize,
        scale: CGFloat,
        mode: ImageDisplayMode
    ) -> Int? {
        guard mode != .actualSize else { return nil }

        let displayPixels = CGSize(width: displaySize.width * scale, height: displaySize.height * scale)
        guard displayPixels.width > 0, displayPixels.height > 0 else { return nil }

        let originalMax = max(imagePixelSize.width, imagePixelSize.height)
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

        let needed = min(originalMax * factor, originalMax)
        guard needed > 1 else { return nil }

        // リサイズ中のキャッシュ揺れを抑えるため128px単位に切り上げる。
        let quantum: CGFloat = 128
        return max(Int(quantum), Int((needed / quantum).rounded(.up)) * Int(quantum))
    }
}

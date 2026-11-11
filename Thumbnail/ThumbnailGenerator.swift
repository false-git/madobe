import CoreGraphics
import Foundation
import ImageIO

enum ThumbnailGenerator {
    /// 元画像をフルデコードせず、長辺 `longEdge` のJPEGサムネイルを作る。
    /// SPEC §8.1 に従い、回転情報は反映し、形式はJPEG固定。
    static func generateJPEG(for url: URL, longEdge: Int, quality: Double = 0.8) -> Data? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            return nil
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }

        return ThumbnailJPEGEncoder.encode(image, quality: quality)
    }
}

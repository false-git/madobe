import CoreGraphics
import Foundation
import ImageIO

enum ImageDecoder {
    /// フルデコードせずに元画像のピクセル寸法を読む。EXIF回転も反映した表示上の寸法を返す。
    static func pixelSize(for url: URL) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? Int,
              var height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else {
            return nil
        }

        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        if (5...8).contains(orientation) {
            swap(&width, &height)
        }
        return CGSize(width: width, height: height)
    }

    /// 表示先のピクセルサイズに合わせたダウンサンプルデコード。
    static func downsample(url: URL, maxPixelSize: Int) -> DecodedImage? {
        let interval = PerformanceLog.signposter.beginInterval("image.downsample")
        defer { PerformanceLog.signposter.endInterval("image.downsample", interval) }

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            return nil
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        return DecodedImage(cgImage: image)
    }

    /// 原寸表示モード用のフルデコード。
    static func fullDecode(url: URL) -> DecodedImage? {
        let interval = PerformanceLog.signposter.beginInterval("image.fullDecode")
        defer { PerformanceLog.signposter.endInterval("image.fullDecode", interval) }

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            return nil
        }

        let imageOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, imageOptions) else {
            return nil
        }
        return DecodedImage(cgImage: image)
    }
}

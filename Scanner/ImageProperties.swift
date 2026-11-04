import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImageProperties: Sendable, Equatable {
    let width: Int
    let height: Int
    let format: String
}

/// ImageIOで画像の寸法・形式を読む。フルデコードはしない。
enum ImagePropertiesReader {
    static func read(url: URL) -> ImageProperties? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              rawWidth > 0, rawHeight > 0 else {
            return nil
        }

        var width = rawWidth
        var height = rawHeight
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        if (5...8).contains(orientation) {
            swap(&width, &height)
        }

        let identifier = CGImageSourceGetType(source) as String?
        let format = identifier
            .flatMap { UTType($0) }
            .flatMap { formatName(for: $0) }
            ?? normalizedExtension(url.pathExtension)

        return ImageProperties(width: width, height: height, format: format)
    }

    private static func formatName(for type: UTType) -> String? {
        guard let extensionName = type.preferredFilenameExtension?.lowercased() else {
            return nil
        }
        return normalizedExtension(extensionName)
    }

    private static func normalizedExtension(_ value: String) -> String {
        switch value.lowercased() {
        case "jpg", "jpeg":
            return "jpeg"
        case "png":
            return "png"
        case "webp":
            return "webp"
        case "heic", "heif":
            return "heic"
        case "gif":
            return "gif"
        default:
            return value.lowercased()
        }
    }
}

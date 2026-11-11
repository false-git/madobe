import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// サムネイル用JPEGの共通エンコード。画像と動画ポスターで同じ形式・品質にする。
enum ThumbnailJPEGEncoder {
    static func encode(_ image: CGImage, quality: Double = 0.8) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }
}

import CoreGraphics

/// デコード済み画像。actor境界を越えるため Sendable として扱う。
/// CGImage は不変で、生成後に書き換えない。
final class DecodedImage: @unchecked Sendable {
    let cgImage: CGImage
    let pixelSize: CGSize

    init(cgImage: CGImage) {
        self.cgImage = cgImage
        self.pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
    }

    var byteCost: Int {
        cgImage.bytesPerRow * cgImage.height
    }
}

import CoreGraphics

/// SPEC §8.1: 256 / 512 の2段。グリッドは表示ピクセルサイズに近い段を使う。
enum ThumbnailSize: Int, CaseIterable, Sendable {
    case small = 256
    case large = 512

    var longEdge: Int { rawValue }

    static func bestFit(forPixelSize pixelSize: CGFloat) -> ThumbnailSize {
        pixelSize > CGFloat(ThumbnailSize.small.rawValue) ? .large : .small
    }
}

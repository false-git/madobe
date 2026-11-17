import CoreGraphics
import Foundation

/// ビューアの自由ズーム状態。倍率は原寸（1画像ピクセル＝1ポイント）を1.0とする。
struct ViewerZoom: Equatable, Sendable {
    var scale: CGFloat
    var offset: CGSize

    static let minScale: CGFloat = 0.05
    static let maxScale: CGFloat = 16.0
    static let identity = ViewerZoom(scale: 1.0, offset: .zero)

    var percent: Int {
        Int((scale * 100).rounded())
    }
}

/// 自由ズームの座標計算。表示領域の中央を原点にしたオフセットで扱う。
enum ViewerZoomGeometry {
    /// トラックパッドの精密スクロール1ポイントあたりの倍率変化。
    static let preciseScrollSensitivity: CGFloat = 0.01
    /// マウスホイール1ノッチあたりの倍率。
    static let wheelZoomStep: CGFloat = 1.125

    static func imagePointSize(
        imagePixelSize: CGSize,
        displayScale: CGFloat
    ) -> CGSize {
        let scale = max(displayScale, 0.0001)
        return CGSize(
            width: imagePixelSize.width / scale,
            height: imagePixelSize.height / scale
        )
    }

    static func fitScale(
        viewport: CGSize,
        imagePixelSize: CGSize,
        displayScale: CGFloat
    ) -> CGFloat {
        let pointSize = imagePointSize(
            imagePixelSize: imagePixelSize,
            displayScale: displayScale
        )
        guard pointSize.width > 0, pointSize.height > 0,
              viewport.width > 0, viewport.height > 0 else {
            return 1
        }
        return min(
            viewport.width / pointSize.width,
            viewport.height / pointSize.height
        )
    }

    static func clampedScale(_ scale: CGFloat) -> CGFloat {
        min(max(scale, ViewerZoom.minScale), ViewerZoom.maxScale)
    }

    static func displaySize(
        scale: CGFloat,
        imagePixelSize: CGSize,
        displayScale: CGFloat
    ) -> CGSize {
        let pointSize = imagePointSize(
            imagePixelSize: imagePixelSize,
            displayScale: displayScale
        )
        return CGSize(
            width: pointSize.width * scale,
            height: pointSize.height * scale
        )
    }

    /// アンカーの下にある画像位置を固定したまま倍率を変える。
    static func zoomed(
        _ zoom: ViewerZoom,
        to newScale: CGFloat,
        anchor: CGPoint,
        viewport: CGSize,
        imagePixelSize: CGSize,
        displayScale: CGFloat
    ) -> ViewerZoom {
        let scale = clampedScale(newScale)
        guard scale > 0, zoom.scale > 0 else {
            return ViewerZoom(scale: scale, offset: .zero)
        }

        let center = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let imagePoint = CGPoint(
            x: (anchor.x - center.x - zoom.offset.width) / zoom.scale,
            y: (anchor.y - center.y - zoom.offset.height) / zoom.scale
        )
        let offset = CGSize(
            width: anchor.x - center.x - imagePoint.x * scale,
            height: anchor.y - center.y - imagePoint.y * scale
        )

        return ViewerZoom(
            scale: scale,
            offset: clampedOffset(
                offset,
                scale: scale,
                viewport: viewport,
                imagePixelSize: imagePixelSize,
                displayScale: displayScale
            )
        )
    }

    static func pan(
        _ zoom: ViewerZoom,
        by delta: CGSize,
        viewport: CGSize,
        imagePixelSize: CGSize,
        displayScale: CGFloat
    ) -> ViewerZoom {
        let offset = CGSize(
            width: zoom.offset.width + delta.width,
            height: zoom.offset.height + delta.height
        )
        return ViewerZoom(
            scale: zoom.scale,
            offset: clampedOffset(
                offset,
                scale: zoom.scale,
                viewport: viewport,
                imagePixelSize: imagePixelSize,
                displayScale: displayScale
            )
        )
    }

    static func clampedOffset(
        _ offset: CGSize,
        scale: CGFloat,
        viewport: CGSize,
        imagePixelSize: CGSize,
        displayScale: CGFloat
    ) -> CGSize {
        let displayed = displaySize(
            scale: scale,
            imagePixelSize: imagePixelSize,
            displayScale: displayScale
        )
        return CGSize(
            width: clampedAxis(
                offset.width,
                viewportLength: viewport.width,
                displayedLength: displayed.width
            ),
            height: clampedAxis(
                offset.height,
                viewportLength: viewport.height,
                displayedLength: displayed.height
            )
        )
    }

    /// スクロール方向とズーム方向を反転させる（2026-11-11の実機確認による）。
    static func preciseScrollFactor(for delta: CGFloat) -> CGFloat {
        CGFloat(exp(Double(-delta * preciseScrollSensitivity)))
    }

    /// スクロール方向とズーム方向を反転させる（2026-11-11の実機確認による）。
    static func wheelScrollFactor(for delta: CGFloat) -> CGFloat {
        CGFloat(pow(Double(wheelZoomStep), Double(-delta)))
    }

    private static func clampedAxis(
        _ offset: CGFloat,
        viewportLength: CGFloat,
        displayedLength: CGFloat
    ) -> CGFloat {
        let limit = max(0, (displayedLength - viewportLength) / 2)
        guard limit > 0 else { return 0 }
        return min(max(offset, -limit), limit)
    }
}

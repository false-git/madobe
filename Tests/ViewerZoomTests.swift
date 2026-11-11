import AppKit
import CoreGraphics
import Testing
@testable import Madobe

@Suite("Viewer zoom")
struct ViewerZoomTests {
    @Test("zoom percent uses actual size as 100 percent")
    func percent() {
        #expect(ViewerZoom(scale: 1, offset: .zero).percent == 100)
        #expect(ViewerZoom(scale: 0.05, offset: .zero).percent == 5)
        #expect(ViewerZoom(scale: 16, offset: .zero).percent == 1600)
    }

    @Test("scale is clamped to the configured range")
    func clampsScale() {
        #expect(ViewerZoomGeometry.clampedScale(0.01) == 0.05)
        #expect(ViewerZoomGeometry.clampedScale(0.5) == 0.5)
        #expect(ViewerZoomGeometry.clampedScale(20) == 16)
    }

    @Test("fit scale uses the image point size")
    func fitScale() {
        let scale = ViewerZoomGeometry.fitScale(
            viewport: CGSize(width: 1_000, height: 800),
            imagePixelSize: CGSize(width: 4_000, height: 3_000),
            displayScale: 2
        )
        #expect(abs(scale - 0.5) < 0.0001)
    }

    @Test("zooming keeps the image point under the anchor")
    func anchorIsStable() {
        let start = ViewerZoom(scale: 1, offset: .zero)
        let anchor = CGPoint(x: 750, y: 200)
        let viewport = CGSize(width: 1_000, height: 800)

        let zoom = ViewerZoomGeometry.zoomed(
            start,
            to: 2,
            anchor: anchor,
            viewport: viewport,
            imagePixelSize: CGSize(width: 1_000, height: 800),
            displayScale: 1
        )
        #expect(zoom.scale == 2)
        #expect(zoom.offset == CGSize(width: -250, height: 200))

        let imagePoint = CGPoint(
            x: (anchor.x - viewport.width / 2 - zoom.offset.width) / zoom.scale,
            y: (anchor.y - viewport.height / 2 - zoom.offset.height) / zoom.scale
        )
        #expect(imagePoint == CGPoint(x: 250, y: -200))
    }

    @Test("an axis that fits stays centered")
    func centeredWhenFits() {
        let start = ViewerZoom(scale: 0.5, offset: .zero)
        let zoom = ViewerZoomGeometry.zoomed(
            start,
            to: 1,
            anchor: CGPoint(x: 900, y: 700),
            viewport: CGSize(width: 1_000, height: 800),
            imagePixelSize: CGSize(width: 1_000, height: 800),
            displayScale: 1
        )
        #expect(zoom.offset == .zero)
    }

    @Test("offset is clamped to the image edges")
    func clampsOffset() {
        let zoom = ViewerZoom(scale: 2, offset: .zero)
        let panned = ViewerZoomGeometry.pan(
            zoom,
            by: CGSize(width: 10_000, height: -10_000),
            viewport: CGSize(width: 1_000, height: 800),
            imagePixelSize: CGSize(width: 1_000, height: 800),
            displayScale: 1
        )
        #expect(panned.offset == CGSize(width: 500, height: -400))
    }

    @Test("panning a small image does nothing")
    func panSmallImage() {
        let zoom = ViewerZoom(scale: 0.5, offset: .zero)
        let panned = ViewerZoomGeometry.pan(
            zoom,
            by: CGSize(width: 100, height: 100),
            viewport: CGSize(width: 1_000, height: 800),
            imagePixelSize: CGSize(width: 1_000, height: 800),
            displayScale: 1
        )
        #expect(panned.offset == .zero)
    }

    @Test("precise scroll and wheel deltas produce zoom factors")
    func scrollFactors() {
        #expect(abs(ViewerZoomGeometry.preciseScrollFactor(for: 0) - 1) < 0.0001)
        #expect(ViewerZoomGeometry.preciseScrollFactor(for: 10) < 1)
        #expect(ViewerZoomGeometry.preciseScrollFactor(for: -10) > 1)
        #expect(abs(ViewerZoomGeometry.wheelScrollFactor(for: 1) - 1 / 1.125) < 0.0001)
        #expect(abs(ViewerZoomGeometry.wheelScrollFactor(for: -1) - 1.125) < 0.0001)
    }

    @Test("zoom decoding uses size buckets below 100 percent")
    func zoomDecodeBuckets() {
        let image = CGSize(width: 4_000, height: 3_000)
        let display = CGSize(width: 1_000, height: 800)

        #expect(ImageCache.maxPixelSize(
            imagePixelSize: image,
            displaySize: display,
            scale: 2,
            mode: .fit,
            zoomScale: 0.5
        ) == 2_048)

        #expect(ImageCache.maxPixelSize(
            imagePixelSize: image,
            displaySize: display,
            scale: 2,
            mode: .fit,
            zoomScale: 0.1
        ) == 512)

        #expect(ImageCache.maxPixelSize(
            imagePixelSize: image,
            displaySize: display,
            scale: 2,
            mode: .fit,
            zoomScale: 1
        ) == nil)

        #expect(ImageCache.maxPixelSize(
            imagePixelSize: image,
            displaySize: display,
            scale: 2,
            mode: .fit,
            zoomScale: 2
        ) == nil)
    }

    @Test("mode changes and explicit resets clear free zoom")
    @MainActor
    func resetsZoom() {
        let state = ViewerState()
        state.freeZoom = ViewerZoom(scale: 2, offset: .zero)

        state.setDisplayMode(.width)
        #expect(state.mode == .width)
        #expect(state.freeZoom == nil)

        state.freeZoom = ViewerZoom(scale: 3, offset: CGSize(width: 10, height: 20))
        state.resetZoom()
        #expect(state.freeZoom == nil)
    }
}

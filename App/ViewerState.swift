import Foundation

@MainActor
@Observable
final class ViewerState {
    var currentImageID: Int64?
    var displayedImageID: Int64?
    var mode: ImageDisplayMode = .fit
    var showsOverlay = true
    /// 自由ズーム中だけ値を持つ。表示モードとは独立して保持する。
    var freeZoom: ViewerZoom?

    func resetZoom() {
        freeZoom = nil
    }

    func setDisplayMode(_ mode: ImageDisplayMode) {
        self.mode = mode
        resetZoom()
    }
}

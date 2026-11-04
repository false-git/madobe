import Foundation

@MainActor
@Observable
final class ViewerState {
    var currentImageID: Int64?
    var displayedImageID: Int64?
    var mode: ImageDisplayMode = .fit
    var showsOverlay = true
}

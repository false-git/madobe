import Foundation

@MainActor
@Observable
final class ViewerState {
    var index = 0
    var mode: ImageDisplayMode = .fit
    var showsOverlay = true
}

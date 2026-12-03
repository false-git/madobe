import AppKit
import SwiftUI

/// SwiftUIの `onDisappear` はビューの再構築でも呼ばれることがあるため、
/// 実際にウィンドウが閉じたときだけ通知する。
struct WindowCloseObserver: NSViewRepresentable {
    let onClose: @MainActor () -> Void

    func makeNSView(context: Context) -> WindowCloseObserverView {
        let view = WindowCloseObserverView()
        view.onClose = onClose
        return view
    }

    func updateNSView(_ nsView: WindowCloseObserverView, context: Context) {
        nsView.onClose = onClose
        nsView.attachToWindowIfNeeded()
    }

    static func dismantleNSView(_ nsView: WindowCloseObserverView, coordinator: ()) {
        nsView.detach()
    }
}

final class WindowCloseObserverView: NSView {
    var onClose: (@MainActor () -> Void)?

    private weak var observedWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachToWindowIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.attachToWindowIfNeeded()
        }
    }

    func attachToWindowIfNeeded() {
        guard let window else { return }
        guard observedWindow !== window else { return }

        detach()
        observedWindow = window
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onClose?()
            }
        }
    }

    func detach() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        closeObserver = nil
        observedWindow = nil
    }
}

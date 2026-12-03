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
    private var observedCenter: NotificationCenter?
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
        observe(center: .default, object: window)
    }

    /// テスト用。NSWindowを作らずに通知の登録・解除だけを確認できる。
    func observe(center: NotificationCenter, object: Any) {
        if let closeObserver {
            (observedCenter ?? .default).removeObserver(closeObserver)
        }
        observedCenter = center
        closeObserver = center.addObserver(
            forName: NSWindow.willCloseNotification,
            object: object,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onClose?()
            }
        }
    }

    func detach() {
        if let closeObserver {
            (observedCenter ?? .default).removeObserver(closeObserver)
        }
        closeObserver = nil
        observedCenter = nil
        observedWindow = nil
    }
}

import AppKit
import SwiftUI

/// SwiftUIのViewが載っているNSWindowの番号を取得する。
struct WindowNumberReader: NSViewRepresentable {
    let onChange: (Int) -> Void

    func makeNSView(context: Context) -> WindowNumberReaderView {
        let view = WindowNumberReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: WindowNumberReaderView, context: Context) {
        nsView.onChange = onChange
        nsView.reportWindowNumber()
    }
}

final class WindowNumberReaderView: NSView {
    var onChange: ((Int) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportWindowNumber()
        DispatchQueue.main.async { [weak self] in
            self?.reportWindowNumber()
        }
    }

    func reportWindowNumber() {
        guard let window else { return }
        let number = window.windowNumber
        guard number > 0 else { return }
        onChange?(number)
    }
}

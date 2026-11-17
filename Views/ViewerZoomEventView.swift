import AppKit
import SwiftUI

/// ビューアのウィンドウでピンチと `⌘`＋スクロールを受ける。
/// ローカルモニタを使い、ビュー領域の外や無効時はイベントを消費しない。
struct ViewerZoomEventView: NSViewRepresentable {
    let isEnabled: Bool
    let isPanEnabled: Bool
    let onMagnify: (_ magnification: CGFloat, _ anchor: CGPoint) -> Void
    let onMagnifyEnded: () -> Void
    let onCommandScroll: (_ delta: CGFloat, _ precise: Bool, _ anchor: CGPoint) -> Void
    let onPan: (_ delta: CGSize, _ precise: Bool) -> Void

    func makeNSView(context: Context) -> ViewerZoomCatcherView {
        let view = ViewerZoomCatcherView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: ViewerZoomCatcherView, context: Context) {
        update(nsView)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: ViewerZoomCatcherView,
        context: Context
    ) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.frame.width,
            height: proposal.height ?? nsView.frame.height
        )
    }

    private func update(_ view: ViewerZoomCatcherView) {
        view.isEnabled = isEnabled
        view.isPanEnabled = isPanEnabled
        view.onMagnify = onMagnify
        view.onMagnifyEnded = onMagnifyEnded
        view.onCommandScroll = onCommandScroll
        view.onPan = onPan
    }
}

final class ViewerZoomCatcherView: NSView {
    var isEnabled = false
    var isPanEnabled = false
    var onMagnify: ((_ magnification: CGFloat, _ anchor: CGPoint) -> Void)?
    var onMagnifyEnded: (() -> Void)?
    var onCommandScroll: ((_ delta: CGFloat, _ precise: Bool, _ anchor: CGPoint) -> Void)?
    var onPan: ((_ delta: CGSize, _ precise: Bool) -> Void)?

    private var magnifyMonitor: Any?
    private var scrollMonitor: Any?

    /// クリックは下のSwiftUIビューへ通す。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installMonitors()
    }

    deinit {
        removeMonitors()
    }

    private func installMonitors() {
        removeMonitors()
        guard window != nil else { return }

        magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) {
            [weak self] event in
            guard let self,
                  self.isEnabled,
                  event.window === self.window,
                  let anchor = self.anchor(for: event) else {
                return event
            }

            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                self.onMagnifyEnded?()
            }
            if event.magnification != 0 {
                self.onMagnify?(event.magnification, anchor)
            }
            return nil
        }

        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) {
            [weak self] event in
            guard let self,
                  self.isEnabled,
                  event.window === self.window,
                  let anchor = self.anchor(for: event) else {
                return event
            }

            let modifiers = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
            let precise = event.hasPreciseScrollingDeltas
            let command = modifiers.contains(.command)
                && !modifiers.contains(.option)
                && !modifiers.contains(.control)

            if command {
                let delta = precise
                    ? event.scrollingDeltaY
                    : (event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.deltaY)
                guard delta != 0 else { return event }
                self.onCommandScroll?(delta, precise, anchor)
                return nil
            }

            guard self.isPanEnabled else { return event }

            var delta = CGSize(
                width: event.scrollingDeltaX,
                height: event.scrollingDeltaY
            )
            if modifiers.contains(.shift) {
                if delta.width == 0 {
                    delta.width = delta.height
                }
                delta.height = 0
            }
            guard delta.width != 0 || delta.height != 0 else { return event }

            self.onPan?(delta, precise)
            return nil
        }
    }

    private func removeMonitors() {
        if let magnifyMonitor {
            NSEvent.removeMonitor(magnifyMonitor)
            self.magnifyMonitor = nil
        }
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
    }

    /// ビュー座標は左下原点なので、SwiftUI側の左上原点へ変換する。
    private func anchor(for event: NSEvent) -> CGPoint? {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return nil }
        return CGPoint(x: point.x, y: bounds.height - point.y)
    }
}

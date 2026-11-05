import AppKit
import SwiftUI

/// メインウィンドウのグリッドだけに、トラックパッドの精密スクロール倍率を適用する。
struct GridScrollEventView: NSViewRepresentable {
    let multiplier: Double

    func makeNSView(context: Context) -> GridScrollCatcherView {
        let view = GridScrollCatcherView()
        view.multiplier = AppSettings.clampGridScrollMultiplier(multiplier)
        return view
    }

    func updateNSView(_ nsView: GridScrollCatcherView, context: Context) {
        nsView.multiplier = AppSettings.clampGridScrollMultiplier(multiplier)
    }
}

final class GridScrollCatcherView: NSView {
    var multiplier = AppSettings.defaultGridScrollMultiplier

    private var scrollMonitor: Any?

    /// クリックやドラッグは下のSwiftUIビューへ通す。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installMonitor()
    }

    deinit {
        removeMonitor()
    }

    private func installMonitor() {
        removeMonitor()
        guard window != nil else { return }

        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) {
            [weak self] event in
            guard let self,
                  event.window === self.window,
                  event.hasPreciseScrollingDeltas else {
                return event
            }

            let point = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(point) else { return event }

            let scale = AppSettings.clampGridScrollMultiplier(self.multiplier)
            guard scale != 1.0 else { return event }
            guard let scrollView = self.enclosingScrollView,
                  let scaled = GridScrollScale.scaledEvent(event, multiplier: scale) else {
                return event
            }

            // 元のイベントは消費し、倍率を掛けたイベントをグリッドの
            // NSScrollViewへ直接渡す。他のペインのスクロールには触れない。
            scrollView.scrollWheel(with: scaled)
            return nil
        }
    }

    private func removeMonitor() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
    }
}

enum GridScrollScale {
    /// 精密スクロールだけに適用する倍率。行デルタのマウスホイールでは nil。
    static func multiplier(for event: NSEvent, configured: Double) -> Double? {
        guard event.hasPreciseScrollingDeltas else { return nil }
        return AppSettings.clampGridScrollMultiplier(configured)
    }

    /// 位相・慣性フェーズをそのまま保持したまま、精密デルタだけを倍率する。
    static func scaledEvent(_ event: NSEvent, multiplier: Double) -> NSEvent? {
        guard let scale = Self.multiplier(for: event, configured: multiplier),
              let cgEvent = event.cgEvent?.copy() else {
            return nil
        }

        let deltaX = event.scrollingDeltaX * scale
        let deltaY = event.scrollingDeltaY * scale
        cgEvent.setIntegerValueField(
            .scrollWheelEventPointDeltaAxis1,
            value: Int64(deltaY.rounded())
        )
        cgEvent.setIntegerValueField(
            .scrollWheelEventPointDeltaAxis2,
            value: Int64(deltaX.rounded())
        )
        cgEvent.setIntegerValueField(
            .scrollWheelEventFixedPtDeltaAxis1,
            value: Int64((deltaY * 65_536).rounded())
        )
        cgEvent.setIntegerValueField(
            .scrollWheelEventFixedPtDeltaAxis2,
            value: Int64((deltaX * 65_536).rounded())
        )
        return NSEvent(cgEvent: cgEvent)
    }
}

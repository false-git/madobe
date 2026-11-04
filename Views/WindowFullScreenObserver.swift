import AppKit
import SwiftUI

/// ウィンドウのネイティブフルスクリーン状態をSwiftUIへ伝える。
struct WindowFullScreenObserver: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isFullScreen: $isFullScreen)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        private let isFullScreen: Binding<Bool>
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var attachTask: Task<Void, Never>?
        private var reconfigureTask: Task<Void, Never>?
        private var retryCount = 0

        init(isFullScreen: Binding<Bool>) {
            self.isFullScreen = isFullScreen
        }

        func attach(to view: NSView) {
            if let window, view.window === window {
                configureForFullScreen(window)
                scheduleReconfigure(window)
                return
            }

            guard let window = view.window else {
                // まだウィンドウに載っていない。少し待って再試行する。
                scheduleRetry(for: view)
                return
            }

            attachTask?.cancel()
            attachTask = nil
            retryCount = 0

            detach()
            self.window = window
            configureForFullScreen(window)
            scheduleReconfigure(window)
            isFullScreen.wrappedValue = window.styleMask.contains(.fullScreen)

            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: NSWindow.didEnterFullScreenNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isFullScreen.wrappedValue = true
                    }
                },
                center.addObserver(
                    forName: NSWindow.didExitFullScreenNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isFullScreen.wrappedValue = false
                    }
                },
                center.addObserver(
                    forName: NSWindow.didBecomeKeyNotification,
                    object: window,
                    queue: .main
                ) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window else { return }
                        self.configureForFullScreen(window)
                    }
                },
                center.addObserver(
                    forName: NSWindow.didBecomeMainNotification,
                    object: window,
                    queue: .main
                ) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window else { return }
                        self.configureForFullScreen(window)
                    }
                }
            ]
        }

        func detach() {
            attachTask?.cancel()
            attachTask = nil
            reconfigureTask?.cancel()
            reconfigureTask = nil
            retryCount = 0

            let center = NotificationCenter.default
            for observer in observers {
                center.removeObserver(observer)
            }
            observers.removeAll()
            window = nil
        }

        /// SwiftUIの `Window` シーンは既定で auxiliary 扱いになり、緑のボタンが
        /// フルスクリーンではなくズームになる。通常のプライマリウィンドウと同じ扱いにする。
        private func configureForFullScreen(_ window: NSWindow) {
            window.collectionBehavior.remove([.fullScreenNone, .fullScreenAuxiliary, .auxiliary])
            window.collectionBehavior.insert([.fullScreenPrimary, .managed, .primary])
        }

        /// SwiftUIがウィンドウ生成後にcollectionBehaviorを戻すことがあるため、
        /// 表示直後の数回だけ再適用する。
        private func scheduleReconfigure(_ window: NSWindow) {
            reconfigureTask?.cancel()
            reconfigureTask = Task { @MainActor [weak self, weak window] in
                for delay in [100, 500, 1_200] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, let self, let window else { return }
                    self.configureForFullScreen(window)
                }
            }
        }

        private func scheduleRetry(for view: NSView) {
            guard attachTask == nil, retryCount < 60 else { return }
            retryCount += 1

            attachTask = Task { @MainActor [weak self, weak view] in
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self, let view else { return }
                self.attachTask = nil
                self.attach(to: view)
            }
        }
    }
}

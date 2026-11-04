import AppKit

/// SwiftUIの `Window` シーンは補助ウィンドウ扱いになり、閉じて開き直すと
/// `collectionBehavior` が戻ることがある。ビューアウィンドウがキー／メインに
/// なるたびにフルスクリーン可能な設定を再適用する。
@MainActor
final class ViewerWindowConfigurator {
    static let shared = ViewerWindowConfigurator()

    private var observers: [NSObjectProtocol] = []
    private var reconfigureTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    private init() {}

    func start() {
        guard observers.isEmpty else { return }

        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            observers.append(center.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let isKey = notification.name == NSWindow.didBecomeKeyNotification
                MainActor.assumeIsolated {
                    let window = isKey ? NSApp.keyWindow : NSApp.mainWindow
                    self?.configureIfViewer(window)
                }
            })
        }
    }

    private func configureIfViewer(_ window: NSWindow?) {
        guard let window, isViewerWindow(window) else { return }
        configure(window)
        scheduleReconfigure(window)
    }

    private func isViewerWindow(_ window: NSWindow) -> Bool {
        if window.title == "ビューア" {
            return true
        }
        return window.identifier?.rawValue.lowercased().contains("viewer") == true
    }

    private func configure(_ window: NSWindow) {
        window.collectionBehavior.remove([
            .fullScreenNone,
            .fullScreenAuxiliary,
            .auxiliary,
        ])
        window.collectionBehavior.insert([
            .fullScreenPrimary,
            .managed,
            .primary,
        ])
    }

    private func scheduleReconfigure(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        reconfigureTasks[key]?.cancel()
        reconfigureTasks[key] = Task { @MainActor [weak self, weak window] in
            for delay in [100, 500, 1_200] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, let window else { return }
                self.configure(window)
            }
            self?.reconfigureTasks.removeValue(forKey: key)
        }
    }
}

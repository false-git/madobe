import AppKit
import SwiftUI

@main
struct MadobeApp: App {
    @State private var library = LibraryStore()
    @State private var viewer = ViewerState()
    @State private var slideshow = SlideshowController()
    @State private var keyboardHelp = KeyboardHelpState()

    init() {
        // このアプリはウィンドウタブを使わない。標準の「Tab Barを表示」も不要。
        NSWindow.allowsAutomaticWindowTabbing = false
        ViewerWindowConfigurator.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(library)
                .environment(viewer)
                .environment(slideshow)
                .environment(keyboardHelp)
        }
        .defaultSize(width: 1_200, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("フォルダを登録…") {
                    library.chooseFolders()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandGroup(after: .sidebar) {
                Button("サムネイルを大きく") {
                    library.increaseGridSize()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("サムネイルを小さく") {
                    library.decreaseGridSize()
                }
                .keyboardShortcut("-", modifiers: .command)
            }

            CommandGroup(after: .textEditing) {
                Button("検索") {
                    library.requestSearchFocus()
                }
                .keyboardShortcut("f", modifiers: .command)
            }

            CommandMenu("ライブラリ") {
                Button("再スキャン") {
                    library.rescanAll()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(library.folders.isEmpty || library.isScanning)
            }

            CommandGroup(after: .help) {
                Button("キーボードショートカット") {
                    let windowNumber = NSApp.keyWindow?.sheetParent?.windowNumber
                        ?? NSApp.keyWindow?.windowNumber
                        ?? 0
                    keyboardHelp.present(from: windowNumber)
                }
            }
        }

        Window("ビューア", id: "viewer") {
            ViewerWindow()
                .environment(library)
                .environment(viewer)
                .environment(slideshow)
                .environment(keyboardHelp)
        }
        .defaultSize(width: 1_200, height: 800)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            SettingsView()
        }
    }
}

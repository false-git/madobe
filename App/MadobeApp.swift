import SwiftUI

@main
struct MadobeApp: App {
    @State private var browser = BrowserState()
    @State private var viewer = ViewerState()
    @State private var library = LibraryRuntime()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(browser)
                .environment(viewer)
                .environment(library)
        }
        .defaultSize(width: 1_200, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("フォルダを開く…") {
                    browser.chooseFolder()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandMenu("表示") {
                Button("サムネイルを大きく") {
                    browser.increaseGridSize()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("サムネイルを小さく") {
                    browser.decreaseGridSize()
                }
                .keyboardShortcut("-", modifiers: .command)
            }
        }

        Window("ビューア", id: "viewer") {
            ViewerWindow()
                .environment(browser)
                .environment(viewer)
        }
        .defaultSize(width: 1_200, height: 800)
        .defaultLaunchBehavior(.suppressed)
    }
}

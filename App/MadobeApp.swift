import SwiftUI

@main
struct MadobeApp: App {
    @State private var library = LibraryStore()
    @State private var viewer = ViewerState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(library)
                .environment(viewer)
        }
        .defaultSize(width: 1_200, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("フォルダを登録…") {
                    library.chooseFolders()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandMenu("ライブラリ") {
                Button("再スキャン") {
                    library.rescanAll()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(library.folders.isEmpty || library.isScanning)
            }

            CommandMenu("表示") {
                Button("サムネイルを大きく") {
                    library.increaseGridSize()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("サムネイルを小さく") {
                    library.decreaseGridSize()
                }
                .keyboardShortcut("-", modifiers: .command)
            }
        }

        Window("ビューア", id: "viewer") {
            ViewerWindow()
                .environment(library)
                .environment(viewer)
        }
        .defaultSize(width: 1_200, height: 800)
        .defaultLaunchBehavior(.suppressed)
    }
}

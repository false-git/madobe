import AppKit
import SwiftUI

/// グリッドとビューアで共有する「Finderに表示」のメニュー項目。
struct FinderRevealMenuItem: View {
    let action: FinderRevealAction

    var body: some View {
        switch action {
        case .disabled:
            Button("Finderに表示") {}
                .disabled(true)
                .help("実在するファイルがありません")

        case .reveal(let paths):
            Button("Finderに表示") {
                reveal(paths)
            }

        case .submenu(let paths):
            Menu("Finderに表示") {
                ForEach(paths, id: \.self) { path in
                    Button(path) {
                        reveal([path])
                    }
                }

                Divider()

                Button("すべて表示") {
                    reveal(paths)
                }
            }
        }
    }

    private func reveal(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(
            paths.map { URL(fileURLWithPath: $0, isDirectory: false) }
        )
    }
}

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
                .help("実在するファイルまたは親ディレクトリがありません")

        case .reveal(let targets):
            Button("Finderに表示") {
                reveal(targets)
            }

        case .submenu(let targets):
            Menu("Finderに表示") {
                ForEach(targets, id: \.self) { target in
                    Button(target.path) {
                        reveal([target])
                    }
                }

                Divider()

                Button("すべて表示") {
                    reveal(targets)
                }
            }
        }
    }

    private func reveal(_ targets: [FinderRevealTarget]) {
        guard !targets.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(
            targets.map {
                URL(fileURLWithPath: $0.path, isDirectory: $0.isDirectory)
            }
        )
    }
}

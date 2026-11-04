import AppKit
import SwiftUI

struct LibraryGridView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.displayScale) private var displayScale

    let onOpen: (LibraryItem) -> Void

    private let spacing: CGFloat = 6

    private var cellWidth: CGFloat {
        CGFloat(library.cellWidth)
    }

    private var longEdge: ThumbnailSize {
        ThumbnailSize.bestFit(forPixelSize: cellWidth * displayScale)
    }

    var body: some View {
        Group {
            if library.items.isEmpty {
                emptyState
            } else {
                grid
            }
        }
        .overlay {
            KeyEventView(onKeyDown: handleKey)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(
                columns: [
                    GridItem(.adaptive(minimum: cellWidth, maximum: cellWidth), spacing: spacing),
                ],
                alignment: .center,
                spacing: spacing
            ) {
                ForEach(library.items) { item in
                    ThumbnailCell(
                        item: item,
                        cellWidth: cellWidth,
                        longEdge: longEdge,
                        isSourceAvailable: library.isSourceAvailable(item),
                        isSelected: item.id == library.selectedImageID,
                        onSelect: {
                            library.select(item)
                        },
                        onOpen: {
                            onOpen(item)
                        }
                    )
                }
            }
            .padding(8)
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let firstResponder = event.window?.firstResponder,
              !(firstResponder is NSTextView) else {
            return false
        }

        guard let item = library.selectedItem else {
            return false
        }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.isDisjoint(with: [.command, .control, .option]) else {
            return false
        }

        if event.keyCode == 36 { // Return
            onOpen(item)
            return true
        }

        guard let characters = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        switch characters {
        case "f":
            Task { await library.toggleFavorite(for: item.imageID) }
            return true
        case "0", "1", "2", "3", "4", "5":
            if let rating = Int(characters) {
                Task { await library.setRating(rating, for: item.imageID) }
                return true
            }
            return false
        case "t":
            library.requestTagInputFocus()
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if library.folders.isEmpty {
            ContentUnavailableView {
                Label("フォルダが登録されていません", systemImage: "folder.badge.plus")
            } description: {
                Text("画像を含むフォルダを登録してください。")
            } actions: {
                Button("フォルダを登録…") {
                    library.chooseFolders()
                }
            }
        } else if library.isLoading || library.isScanning {
            ProgressView("読み込み中…")
        } else {
            ContentUnavailableView(
                "画像がありません",
                systemImage: "photo.on.rectangle.angled",
                description: Text("このフォルダには対応形式の画像が見つかりませんでした。")
            )
        }
    }
}

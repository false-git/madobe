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

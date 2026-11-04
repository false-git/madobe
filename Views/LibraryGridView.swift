import AppKit
import SwiftUI

struct LibraryGridView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.displayScale) private var displayScale

    let onOpen: (LibraryItem) -> Void

    private let spacing: CGFloat = 6

    @State private var columnCount = 1
    @State private var scrollNonce = 0
    @State private var scrollRequest: ScrollRequest?
    @State private var showsCollectionPicker = false
    @State private var pickerImageIDs: [Int64] = []

    private struct ScrollRequest: Equatable {
        let imageID: Int64
        let nonce: Int
    }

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
        .sheet(isPresented: $showsCollectionPicker) {
            CollectionPickerView(imageIDs: pickerImageIDs)
        }
    }

    private var grid: some View {
        GeometryReader { proxy in
            let availableWidth = max(1, proxy.size.width - 16)
            let count = max(1, Int((availableWidth + spacing) / (cellWidth + spacing)))
            let columns = Array(
                repeating: GridItem(.fixed(cellWidth), spacing: spacing),
                count: count
            )

            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVGrid(
                        columns: columns,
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
                            .id(item.id)
                            .contextMenu {
                                Button("コレクションへ追加…") {
                                    pickerImageIDs = [item.imageID]
                                    showsCollectionPicker = true
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                .onAppear {
                    columnCount = count
                }
                .onChange(of: count) { _, newValue in
                    columnCount = newValue
                }
                .onChange(of: scrollRequest) { _, request in
                    guard let request else { return }
                    scrollProxy.scrollTo(request.imageID, anchor: .center)
                }
            }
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

        switch event.keyCode {
        case 123: // ←
            moveSelection(.left)
            return true
        case 124: // →
            moveSelection(.right)
            return true
        case 125: // ↓
            moveSelection(.down)
            return true
        case 126: // ↑
            moveSelection(.up)
            return true
        default:
            break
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
        case "c":
            pickerImageIDs = [item.imageID]
            showsCollectionPicker = true
            return true
        default:
            return false
        }
    }

    private func moveSelection(_ direction: GridNavigation.Direction) {
        let current = library.items.firstIndex(where: { $0.id == library.selectedImageID })

        guard let target = GridNavigation.targetIndex(
            current: current,
            itemCount: library.items.count,
            columnCount: columnCount,
            direction: direction
        ) else {
            return
        }
        guard target != current else { return }

        let item = library.items[target]
        library.select(item)
        scrollNonce += 1
        scrollRequest = ScrollRequest(imageID: item.id, nonce: scrollNonce)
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

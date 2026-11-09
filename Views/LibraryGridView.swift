import AppKit
import SwiftUI

struct LibraryGridView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(KeyboardHelpState.self) private var keyboardHelp
    @Environment(\.displayScale) private var displayScale
    @AppStorage(AppSettings.gridScrollMultiplierKey)
    private var gridScrollMultiplier = AppSettings.defaultGridScrollMultiplier

    let onOpen: (LibraryItem) -> Void

    private let spacing: CGFloat = 6

    @State private var columnCount = 1
    @State private var scrollNonce = 0
    @State private var scrollRequest: ScrollRequest?
    @State private var collectionPickerRequest: CollectionPickerRequest?
    @State private var dropTargetID: Int64?
    @State private var isTailDropTargeted = false

    private struct ScrollRequest: Equatable {
        let imageID: Int64
        let nonce: Int
    }

    /// シートの表示と画像IDを同時に渡す。表示状態と配列を別々に更新すると、
    /// シートが空の配列を掴むことがある。
    private struct CollectionPickerRequest: Identifiable {
        let id = UUID()
        let imageIDs: [Int64]
    }

    private var cellWidth: CGFloat {
        CGFloat(library.cellWidth)
    }

    private var longEdge: ThumbnailSize {
        ThumbnailSize.bestFit(forPixelSize: cellWidth * displayScale)
    }

    private var collectionID: Int64? {
        if case .collection(let id) = library.filter {
            return id
        }
        return nil
    }

    var body: some View {
        ZStack {
            grid

            if library.items.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay {
            KeyEventView(onKeyDown: handleKey)
        }
        .sheet(item: $collectionPickerRequest) { request in
            CollectionPickerView(imageIDs: request.imageIDs)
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
                    VStack(spacing: 0) {
                        LazyVGrid(
                            columns: columns,
                            alignment: .center,
                            spacing: spacing
                        ) {
                            ForEach(library.items) { item in
                                cell(for: item)
                            }
                        }

                        if collectionID != nil {
                            tailDropZone
                        }
                    }
                    .padding(8)
                    .background {
                        GridScrollEventView(
                            multiplier: AppSettings.clampGridScrollMultiplier(
                                gridScrollMultiplier
                            )
                        )
                    }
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

    private func cell(for item: LibraryItem) -> some View {
        let ids = dragIDs(for: item)

        return ThumbnailCell(
            item: item,
            cellWidth: cellWidth,
            longEdge: longEdge,
            isSourceAvailable: library.isSourceAvailable(item),
            isSelected: library.selectedImageIDs.contains(item.id),
            onSelect: {
                let modifiers = NSApp.currentEvent?.modifierFlags ?? []
                library.select(item, modifiers: modifiers)
            },
            onOpen: {
                onOpen(item)
            }
        )
        .id(item.id)
        .draggable(DragPayload.string(for: ids)) {
            Text("\(ids.count)枚")
        }
        .dropDestination(for: String.self) { values, _ in
            handleDrop(values, before: item)
        } isTargeted: { targeted in
            guard collectionID != nil else { return }
            if targeted {
                dropTargetID = item.id
            } else if dropTargetID == item.id {
                dropTargetID = nil
            }
        }
        .overlay(alignment: .leading) {
            if collectionID != nil, dropTargetID == item.id {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 3)
                    .padding(.vertical, 2)
            }
        }
        .contextMenu {
            FinderRevealMenuItem(action: finderRevealAction(for: item))

            Divider()

            if library.targetCollection != nil {
                Button("追加先に追加") {
                    addSelectionToTarget(item)
                }
            }

            Button("コレクションへ追加…") {
                presentCollectionPicker(for: item)
            }

            if collectionID != nil {
                Divider()

                Button("前へ移動") {
                    selectIfNeeded(item)
                    Task { await library.moveSelectedImages(by: -1) }
                }

                Button("後ろへ移動") {
                    selectIfNeeded(item)
                    Task { await library.moveSelectedImages(by: 1) }
                }

                Button("コレクションから削除", role: .destructive) {
                    let targetIDs = library.selectedImageIDs.contains(item.imageID)
                        ? library.orderedSelectionIDs
                        : [item.imageID]
                    Task { await library.removeImagesFromCurrentCollection(targetIDs) }
                }
            }
        }
    }

    @ViewBuilder
    private var tailDropZone: some View {
        Color.clear
            .frame(height: 80)
            .contentShape(Rectangle())
            .overlay {
                if isTailDropTargeted {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.accentColor, lineWidth: 2)
                        .padding(4)
                }
            }
            .dropDestination(for: String.self) { values, _ in
                handleDrop(values, at: library.items.count)
            } isTargeted: { targeted in
                isTailDropTargeted = targeted
            }
    }

    private func dragIDs(for item: LibraryItem) -> [Int64] {
        if library.selectedImageIDs.contains(item.imageID) {
            let selected = library.orderedSelectionIDs
            return selected.isEmpty ? [item.imageID] : selected
        }
        return [item.imageID]
    }

    private func selectIfNeeded(_ item: LibraryItem) {
        if !library.selectedImageIDs.contains(item.imageID) {
            library.select(item)
        }
    }

    private func finderRevealAction(for item: LibraryItem) -> FinderRevealAction {
        let imageIDs: [Int64]
        if library.selectedImageIDs.contains(item.imageID) {
            let selected = library.orderedSelectionIDs
            imageIDs = selected.isEmpty ? [item.imageID] : selected
        } else {
            imageIDs = [item.imageID]
        }
        return library.finderRevealAction(for: imageIDs)
    }

    private func presentCollectionPicker(for item: LibraryItem) {
        selectIfNeeded(item)
        let selected = library.orderedSelectionIDs
        collectionPickerRequest = CollectionPickerRequest(
            imageIDs: selected.isEmpty ? [item.imageID] : selected
        )
    }

    private func addSelectionToTarget(_ item: LibraryItem) {
        selectIfNeeded(item)
        let selected = library.orderedSelectionIDs
        let imageIDs = selected.isEmpty ? [item.imageID] : selected
        Task { @MainActor in
            _ = await library.addToTargetCollection(imageIDs)
        }
    }

    private func addSelectionToTargetOrPresentPicker(_ item: LibraryItem) {
        selectIfNeeded(item)
        let selected = library.orderedSelectionIDs
        let imageIDs = selected.isEmpty ? [item.imageID] : selected
        Task { @MainActor in
            let outcome = await library.addToTargetCollection(imageIDs)
            if outcome == .noTarget {
                presentCollectionPicker(for: item)
            }
        }
    }

    @discardableResult
    private func handleDrop(_ values: [String], before item: LibraryItem) -> Bool {
        let index = library.items.firstIndex(where: { $0.id == item.id })
            ?? library.items.count
        return handleDrop(values, at: index)
    }

    @discardableResult
    private func handleDrop(_ values: [String], at index: Int) -> Bool {
        guard collectionID != nil else { return false }
        guard let imageIDs = values.lazy
            .compactMap({ DragPayload.imageIDs(from: $0) })
            .first(where: { !$0.isEmpty }) else {
            return false
        }

        dropTargetID = nil
        isTailDropTargeted = false

        let existingIDs = Set(library.items.map(\.id))
        if Set(imageIDs).isSubset(of: existingIDs) {
            Task { await library.moveImages(imageIDs, toIndex: index) }
        } else {
            // 別の一覧からのドロップは末尾に追加する。
            Task { await library.addImagesToCurrentCollection(imageIDs) }
        }
        return true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let firstResponder = event.window?.firstResponder,
              !(firstResponder is NSTextView) else {
            return false
        }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.isDisjoint(with: [.command, .control, .option]) else {
            return false
        }

        if KeyboardShortcutTrigger.shouldPresentHelp(
            characters: event.characters,
            isTextInput: firstResponder is NSTextView
        ) {
            keyboardHelp.present(from: event.window?.windowNumber ?? 0)
            return true
        }

        guard let item = library.selectedItem else {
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
        case 51, 117: // Delete / Forward Delete
            guard collectionID != nil else { return false }
            let ids = library.orderedSelectionIDs
            guard !ids.isEmpty else { return false }
            Task { await library.removeImagesFromCurrentCollection(ids) }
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
            addSelectionToTargetOrPresentPicker(item)
            return true
        default:
            return false
        }
    }

    private func moveSelection(_ direction: GridNavigation.Direction) {
        let current = library.items.firstIndex(where: {
            $0.id == library.primarySelectedImageID
        })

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
        if library.isSearchActive {
            ContentUnavailableView {
                Label("検索結果がありません", systemImage: "magnifyingglass")
            } description: {
                Text("検索語や絞り込み条件を変えてください。")
            } actions: {
                Button("条件をクリア") {
                    library.clearSearch()
                }
                .focusable(false)
            }
        } else if collectionID != nil {
            ContentUnavailableView {
                Label("コレクションは空です", systemImage: "rectangle.stack")
            } description: {
                Text("グリッドから画像をドラッグするか、Cキーで追加してください。")
            }
        } else if library.folders.isEmpty {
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

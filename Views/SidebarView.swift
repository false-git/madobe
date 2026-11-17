import SwiftUI

struct SidebarView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(SlideshowController.self) private var slideshow
    @State private var folderToRemove: FolderRecord?
    @State private var showsNewCollection = false
    @State private var collectionToRename: CollectionRecord?
    @State private var collectionToDelete: CollectionRecord?
    @State private var collectionDropTargetID: Int64?

    var body: some View {
        List(selection: Binding<LibraryFilter?>(
            get: { library.filter },
            set: { value in
                if let value {
                    if slideshow.isActive {
                        slideshow.stop()
                    }
                    library.selectFilter(value)
                }
            }
        )) {
            Section("ライブラリ") {
                filterRow("すべて", systemImage: "photo.on.rectangle.angled", filter: .all)
                filterRow("お気に入り", systemImage: "heart", filter: .favorites)
                filterRow("★4以上", systemImage: "star", filter: .ratingAtLeast(4))
                filterRow("最近追加", systemImage: "clock", filter: .recentlyAdded)
                filterRow("最近見た", systemImage: "clock.arrow.circlepath", filter: .recentlyViewed)
                filterRow("実体なし", systemImage: "photo.badge.exclamationmark", filter: .missing)
                    .contextMenu {
                        Button("実体なしをライブラリから削除…") {
                            slideshow.stop()
                            library.beginMissingPurge()
                        }
                    }
            }

            Section {
                ForEach(library.collections) { collection in
                    if let id = collection.id {
                        collectionRow(collection, id: id)
                            .tag(LibraryFilter.collection(id))
                    }
                }
            } header: {
                HStack {
                    Text("コレクション")
                    Spacer()
                    Button {
                        showsNewCollection = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("新規コレクション")
                }
            }

            Section("フォルダ") {
                ForEach(folderRows) { row in
                    switch row {
                    case .groupHeader(let group):
                        folderGroupHeaderRow(group)
                    case .folder(let sidebarFolder):
                        if let folder = foldersByID[sidebarFolder.id] {
                            folderRow(
                                folder,
                                id: sidebarFolder.id,
                                depth: sidebarFolder.depth,
                                childGroup: sidebarFolder.childGroup
                            )
                            .tag(LibraryFilter.folder(sidebarFolder.id))
                        }
                    }
                }
            }

            Section("タグ") {
                ForEach(library.tags) { tag in
                    if let id = tag.id {
                        filterRow(tag.name, systemImage: "tag", filter: .tag(id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                missingRepairStatus
                backfillStatus
                scanStatus
            }
        }
        .confirmationDialog(
            "フォルダを登録解除しますか？",
            isPresented: Binding(
                get: { folderToRemove != nil },
                set: { if !$0 { folderToRemove = nil } }
            ),
            presenting: folderToRemove
        ) { folder in
            Button("登録解除", role: .destructive) {
                folderToRemove = nil
                slideshow.stop()
                Task { await library.removeFolder(folder) }
            }
            Button("キャンセル", role: .cancel) {
                folderToRemove = nil
            }
        } message: { _ in
            Text("画像と評価は残ります。")
        }
        .sheet(isPresented: $showsNewCollection) {
            CollectionNameSheet(
                title: "新規コレクション",
                existingNames: library.collections.map(\.name)
            ) { name in
                Task { await library.createCollection(name: name) }
            }
        }
        .sheet(item: $collectionToRename) { collection in
            CollectionNameSheet(
                title: "コレクション名を変更",
                initialName: collection.name,
                existingNames: library.collections
                    .filter { $0.id != collection.id }
                    .map(\.name)
            ) { name in
                Task { await library.renameCollection(collection, name: name) }
            }
        }
        .confirmationDialog(
            "コレクションを削除しますか？",
            isPresented: Binding(
                get: { collectionToDelete != nil },
                set: { if !$0 { collectionToDelete = nil } }
            ),
            presenting: collectionToDelete
        ) { collection in
            Button("削除", role: .destructive) {
                collectionToDelete = nil
                slideshow.stop()
                Task { await library.deleteCollection(collection) }
            }
            Button("キャンセル", role: .cancel) {
                collectionToDelete = nil
            }
        } message: { _ in
            Text("画像と評価は削除されません。")
        }
    }

    private func filterRow(
        _ title: String,
        systemImage: String,
        filter: LibraryFilter
    ) -> some View {
        HStack(spacing: 6) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
            Spacer()
            Text("\(library.count(for: filter))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        // List(selection:)のSelectionValueはLibraryFilter（非Optional）。
        // Optionalでタグ付けするとクリックがselectionに反映されない。
        .tag(filter)
    }

    private func folderRow(
        _ folder: FolderRecord,
        id: Int64,
        depth: Int,
        childGroup: FolderSidebarGroup?
    ) -> some View {
        HStack(spacing: 6) {
            Group {
                if let childGroup {
                    Button {
                        library.toggleFolderGroup(childGroup.id)
                    } label: {
                        Image(systemName: childGroup.isExpanded
                            ? "chevron.down"
                            : "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                    }
                    .buttonStyle(.borderless)
                    .help(childGroup.isExpanded ? "折りたたむ" : "開く")
                } else {
                    Color.clear
                        .frame(width: 12, height: 1)
                }
            }

            Image(systemName: "folder")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(displayName(for: folder))
                    .lineLimit(1)

                if folder.lastScanError != nil {
                    Text("要確認")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Spacer()

            Text("\(library.count(for: .folder(id)))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            if library.unreachableFolderIDs.contains(id) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.orange)
            }
        }
        .padding(.leading, CGFloat(depth) * 12)
        .contextMenu {
            Button("登録解除", role: .destructive) {
                folderToRemove = folder
            }
            Button("このフォルダを再スキャン") {
                library.rescan(folder)
            }
            .disabled(library.isScanning)
        }
        .help(helpText(for: folder))
    }

    private func folderGroupHeaderRow(_ group: FolderSidebarGroup) -> some View {
        Button {
            library.toggleFolderGroup(group.id)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: group.isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption2)
                    .frame(width: 12)

                Text(group.label)
                    .lineLimit(1)

                Spacer()

                Text("\(folderGroupCount(group))")
                    .font(.caption)
                    .monospacedDigit()

                Color.clear
                    .frame(width: 12, height: 1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.leading, CGFloat(group.depth) * 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(group.id)
    }

    private func folderGroupCount(_ group: FolderSidebarGroup) -> Int {
        group.allFolderIDs.reduce(0) { total, folderID in
            total + library.count(for: .folder(folderID))
        }
    }

    private var folderRows: [FolderSidebarRow] {
        FolderSidebarTree.makeRows(
            folders: library.folders,
            collapsedGroupIDs: library.collapsedFolderGroupIDs
        )
    }

    private var foldersByID: [Int64: FolderRecord] {
        Dictionary(
            uniqueKeysWithValues: library.folders.compactMap { folder in
                folder.id.map { ($0, folder) }
            }
        )
    }

    private func collectionRow(_ collection: CollectionRecord, id: Int64) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "rectangle.stack")
                .foregroundStyle(.secondary)

            Text(collection.name)
                .lineLimit(1)

            if library.isTargetCollection(collection) {
                Image(systemName: "scope")
                    .foregroundStyle(Color.accentColor)
                    .help("追加先")
            }

            Spacer()

            Text("\(library.count(for: .collection(id)))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .background(
            collectionDropTargetID == id
                ? Color.accentColor.opacity(0.14)
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 4)
        )
        .dropDestination(for: String.self) { values, _ in
            guard let imageIDs = values.lazy
                .compactMap({ DragPayload.imageIDs(from: $0) })
                .first(where: { !$0.isEmpty }) else {
                return false
            }
            Task { await library.addImages(imageIDs, to: collection) }
            return true
        } isTargeted: { targeted in
            if targeted {
                collectionDropTargetID = id
            } else if collectionDropTargetID == id {
                collectionDropTargetID = nil
            }
        }
        .contextMenu {
            Button {
                library.toggleTargetCollection(collection)
            } label: {
                if library.isTargetCollection(collection) {
                    Label("追加先を解除", systemImage: "checkmark")
                } else {
                    Label("追加先に設定", systemImage: "scope")
                }
            }

            Divider()

            Button("名前を変更") {
                collectionToRename = collection
            }
            Button("削除", role: .destructive) {
                collectionToDelete = collection
            }
        }
    }

    @ViewBuilder
    private var missingRepairStatus: some View {
        if let repair = library.missingRepair,
           case .running(let checked, let repaired) = repair.state {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(repaired > 0
                        ? "実体なしを確認中: \(checked)件 / \(repaired)件を修復"
                        : "実体なしを確認中: \(checked)件")
                        .font(.caption)
                        .monospacedDigit()
                        .lineLimit(2)
                    Spacer()
                }
            }
            .padding(10)
            .background(.bar)
        }
    }

    @ViewBuilder
    private var backfillStatus: some View {
        if let backfill = library.metadataBackfill, backfill.isRunning {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(backfill.total > 0
                        ? "メタデータ解析中: \(backfill.processed) / \(backfill.total)"
                        : "メタデータを確認中…")
                        .font(.caption)
                        .monospacedDigit()
                    Spacer()
                }

                if backfill.total > 0 {
                    ProgressView(value: backfill.progress)
                        .controlSize(.mini)
                }
            }
            .padding(10)
            .background(.bar)
        }
    }

    @ViewBuilder
    private var scanStatus: some View {
        if library.isScanning {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("スキャン中")
                        .font(.callout)
                    Spacer()
                    Button("中止") {
                        library.cancelScan()
                    }
                    .controlSize(.small)
                }

                if let progress = library.scanProgress {
                    Text("\(phaseLabel(progress.phase)): \(progress.filesSeen) 枚を確認 / \(progress.filesHashed) 枚を解析")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(10)
            .background(.bar)
        }
    }

    private func displayName(for folder: FolderRecord) -> String {
        folder.label ?? URL(fileURLWithPath: folder.path, isDirectory: true).lastPathComponent
    }

    private func helpText(for folder: FolderRecord) -> String {
        var lines = [folder.path]
        lines.append(
            FolderWatcher.isLocalPath(folder.path)
                ? "自動更新: ローカルフォルダを監視"
                : "自動更新: 手動再スキャン"
        )
        if let error = folder.lastScanError {
            lines.append(error)
        }
        return lines.joined(separator: "\n")
    }

    private func phaseLabel(_ phase: ScanProgress.Phase) -> String {
        switch phase {
        case .enumerating: return "列挙"
        case .hashing: return "解析"
        case .writing: return "登録"
        case .missing: return "消失確認"
        case .reconciling: return "移動の整理"
        case .finished: return "完了"
        }
    }
}

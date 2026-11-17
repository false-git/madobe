import AppKit
import SwiftUI

struct InspectorView: View {
    @Environment(LibraryStore.self) private var library

    @State private var preview: NSImage?
    @State private var metadata: ImageMetadataRecord?
    @State private var filePaths: [ImageFilePath] = []
    @State private var isLoadingMetadata = false
    @State private var pathDeletionRequest: PathDeletionRequest?

    private struct PathDeletionRequest: Identifiable, Equatable {
        let imageID: Int64
        let path: String

        var id: String { "\(imageID)|\(path)" }
    }

    var body: some View {
        Group {
            if let item = library.selectedItem {
                inspector(for: item)
            } else {
                ContentUnavailableView(
                    "画像を選択",
                    systemImage: "photo",
                    description: Text("グリッドの画像を選択すると情報が表示されます。")
                )
            }
        }
        .navigationTitle("インスペクタ")
    }

    private func inspector(for item: LibraryItem) -> some View {
        let sourceAvailable = library.isSourceAvailable(item)
        let paths = Self.resolvedPaths(filePaths, item: item)
        let lastSeenPath = paths.isEmpty ? item.lastSeenPath : nil

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if library.selectedImageIDs.count > 1 {
                    Text("\(library.selectedImageIDs.count)枚を選択中")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                previewView(for: item, sourceAvailable: sourceAvailable)

                Text(fileName(for: item))
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.middle)

                HStack(spacing: 4) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            Task {
                                let rating = star == item.rating ? 0 : star
                                await library.setRating(rating, for: item.imageID)
                            }
                        } label: {
                            Image(systemName: star <= item.rating ? "star.fill" : "star")
                                .foregroundStyle(star <= item.rating ? Color.yellow : Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("★\(star)")
                    }

                    Spacer()

                    Button {
                        Task {
                            await library.toggleFavorite(for: item.imageID)
                        }
                    } label: {
                        Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                            .foregroundStyle(item.isFavorite ? Color.pink : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(item.isFavorite ? "お気に入りから外す" : "お気に入りに追加")
                }

                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                    detailRow("寸法", "\(item.width) × \(item.height)")
                    detailRow("形式", item.format.uppercased())
                    if item.mediaType == .video {
                        detailRow(
                            "再生時間",
                            VideoDurationFormatter.string(milliseconds: item.durationMS) ?? "-"
                        )
                    }
                    detailRow("状態", statusLabel(for: item, sourceAvailable: sourceAvailable))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("パス")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !paths.isEmpty {
                        ForEach(paths, id: \.path) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.path)
                                        .font(.caption)
                                        .textSelection(.enabled)
                                        .lineLimit(3)
                                        .truncationMode(.middle)
                                        .foregroundStyle(entry.isMissing ? Color.secondary : Color.primary)
                                    if entry.isMissing {
                                        Text("実体なし")
                                            .font(.caption2)
                                            .foregroundStyle(.red)
                                    }
                                }

                                Spacer(minLength: 0)

                                if entry.isMissing {
                                    Button {
                                        pathDeletionRequest = PathDeletionRequest(
                                            imageID: item.imageID,
                                            path: entry.path
                                        )
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.secondary)
                                    .help("このパスの記録を削除…")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contextMenu {
                                if entry.isMissing {
                                    Button("記録を削除…", role: .destructive) {
                                        pathDeletionRequest = PathDeletionRequest(
                                            imageID: item.imageID,
                                            path: entry.path
                                        )
                                    }
                                }
                            }
                        }
                    } else if let lastSeenPath {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("最後に確認されたパス")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                            Text(lastSeenPath)
                                .font(.caption)
                                .textSelection(.enabled)
                                .lineLimit(3)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                            Text("現在このパスには別の内容があります")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("登録されていたファイル行がありません")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                MetadataInspectorSection(
                    metadata: metadata,
                    isLoading: isLoadingMetadata
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text("タグ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TagEditorView(
                        imageID: item.imageID,
                        focusTrigger: library.tagFocusRequest
                    )
                    .id(item.imageID)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: "\(item.imageID)_\(library.dataRevision)") {
            filePaths = []
            let paths = await library.filePaths(for: item.imageID)
            guard !Task.isCancelled else { return }
            filePaths = paths
        }
        .task(id: "\(item.imageID)_\(library.metadataRevision)") {
            if metadata?.imageID != item.imageID {
                metadata = nil
            }
            isLoadingMetadata = true
            let loaded = await library.imageMetadata(for: item.imageID)
            guard !Task.isCancelled else { return }
            metadata = loaded
            isLoadingMetadata = false
        }
        .task(id: previewID(for: item, sourceAvailable: sourceAvailable)) {
            preview = nil

            let sourceURL = sourceAvailable
                ? item.sourcePath.map { URL(fileURLWithPath: $0, isDirectory: false) }
                : nil

            guard let data = await ThumbnailStore.shared.thumbnailData(
                identity: item.sha256,
                sourceURL: sourceURL,
                sourcePath: item.sourcePath,
                sourceSize: item.sourceSize,
                sourceMTime: item.sourceMTime,
                durationMS: item.durationMS,
                mediaType: item.mediaType,
                size: .large,
                isSourceAvailable: sourceAvailable
            ) else {
                return
            }
            preview = NSImage(data: data)
        }
        .confirmationDialog(
            "パスの記録を削除しますか？",
            isPresented: Binding(
                get: { pathDeletionRequest != nil },
                set: { isPresented in
                    if !isPresented {
                        pathDeletionRequest = nil
                    }
                }
            ),
            titleVisibility: .visible,
            presenting: pathDeletionRequest
        ) { request in
            Button("記録を削除", role: .destructive) {
                pathDeletionRequest = nil
                Task {
                    await library.deleteMissingFileRecord(
                        imageID: request.imageID,
                        path: request.path
                    )
                }
            }
            Button("キャンセル", role: .cancel) {
                pathDeletionRequest = nil
            }
        } message: { request in
            Text(
                "\(request.path)\n\nこの操作は取り消せません。画像ファイル自体は削除されません。"
            )
        }
    }

    private func previewView(for item: LibraryItem, sourceAvailable: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(.quaternary)

            if let preview {
                Image(nsImage: preview)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(4)
            } else {
                Image(systemName: item.isMissing
                    ? "photo.badge.exclamationmark"
                    : (sourceAvailable
                        ? (item.mediaType == .video ? "video" : "photo")
                        : "wifi.slash"))
                    .font(.title)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .monospacedDigit()
        }
    }

    private func fileName(for item: LibraryItem) -> String {
        guard let path = item.sourcePath else { return "実体なし" }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private func statusLabel(for item: LibraryItem, sourceAvailable: Bool) -> String {
        if item.isMissing { return "実体なし" }
        if !sourceAvailable { return "オフライン" }
        return "利用可能"
    }

    private func previewID(for item: LibraryItem, sourceAvailable: Bool) -> String {
        "\(item.sha256)_\(sourceAvailable)_\(item.sourcePath ?? "")"
    }

    /// 全パス取得が空でも、代表パスが残っていれば実体なしとして表示する。
    static func resolvedPaths(
        _ filePaths: [ImageFilePath],
        item: LibraryItem
    ) -> [ImageFilePath] {
        if !filePaths.isEmpty {
            return filePaths
        }
        guard let path = item.sourcePath, !path.isEmpty else {
            return []
        }
        return [ImageFilePath(path: path, isMissing: item.isMissing)]
    }
}

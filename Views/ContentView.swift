import SwiftUI

struct ContentView: View {
    @Environment(BrowserState.self) private var browser
    @Environment(ViewerState.self) private var viewer
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(minWidth: 640, minHeight: 480)
        .task {
            await ThumbnailPruner.shared.pruneIfNeeded()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button("フォルダを開く…") {
                browser.chooseFolder()
            }

            if let folderURL = browser.folderURL {
                Text(folderURL.path)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if browser.isLoading {
                ProgressView()
                    .controlSize(.small)
            }

            if !browser.imageURLs.isEmpty {
                Text("\(browser.imageURLs.count) 枚")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Slider(
                value: Binding(
                    get: { browser.cellWidth },
                    set: { browser.setCellWidth($0) }
                ),
                in: AppSettings.minGridCellWidth...AppSettings.maxGridCellWidth
            )
            .frame(width: 120)
            .help("サムネイルの大きさ")
        }
        .padding(12)
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage = browser.errorMessage {
            ContentUnavailableView(
                "フォルダを読み込めません",
                systemImage: "exclamationmark.triangle",
                description: Text(errorMessage)
            )
        } else if browser.folderURL == nil {
            ContentUnavailableView(
                "フォルダが選択されていません",
                systemImage: "photo.on.rectangle.angled",
                description: Text("画像を含むフォルダを開いてください。")
            )
        } else if browser.imageURLs.isEmpty {
            if browser.isLoading {
                ProgressView("読み込み中…")
            } else {
                ContentUnavailableView(
                    "画像がありません",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("対応形式（PNG / JPEG / WebP / HEIC / GIF）の画像が見つかりませんでした。")
                )
            }
        } else {
            ThumbnailGrid(urls: browser.imageURLs, cellWidth: CGFloat(browser.cellWidth)) { index in
                viewer.index = index
                openWindow(id: "viewer")
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(BrowserState())
        .environment(ViewerState())
}

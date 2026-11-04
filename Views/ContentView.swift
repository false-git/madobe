import SwiftUI

struct ContentView: View {
    @State private var source = FolderImageSource()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(minWidth: 640, minHeight: 480)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button("フォルダを開く…") {
                source.chooseFolder()
            }

            if let folderURL = source.folderURL {
                Text(folderURL.path)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if !source.imageURLs.isEmpty {
                Text("\(source.imageURLs.count) 枚")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage = source.errorMessage {
            ContentUnavailableView(
                "フォルダを読み込めません",
                systemImage: "exclamationmark.triangle",
                description: Text(errorMessage)
            )
        } else if source.imageURLs.isEmpty {
            ContentUnavailableView(
                "フォルダが選択されていません",
                systemImage: "photo.on.rectangle.angled",
                description: Text("画像を含むフォルダを開いてください。")
            )
        } else {
            List(source.imageURLs, id: \.self) { url in
                Text(url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .listStyle(.inset)
        }
    }
}

#Preview {
    ContentView()
}

import SwiftUI

/// 選択中の画像をコレクションへ追加するシート。グリッドとビューアの `C` から開く。
struct CollectionPickerView: View {
    let imageIDs: [Int64]

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var message: String?
    @State private var isWorking = false

    private var canCreate: Bool {
        !isWorking
            && !PathNormalizer.collectionName(newName).isEmpty
            && !library.collections.contains {
                $0.name == PathNormalizer.collectionName(newName)
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("コレクションへ追加")
                    .font(.headline)
                Spacer()
                Text("\(imageIDs.count)枚")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if library.collections.isEmpty {
                Text("コレクションがありません。下の欄から作成できます。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(library.collections) { collection in
                            Button {
                                add(to: collection)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "rectangle.stack")
                                        .foregroundStyle(.secondary)
                                    Text(collection.name)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(library.collectionCount(for: collection))")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)
                            .disabled(isWorking || imageIDs.isEmpty)
                        }
                    }
                }
                .frame(height: min(240, CGFloat(max(library.collections.count, 1)) * 30))
            }

            Divider()

            HStack(spacing: 8) {
                TextField("新規コレクション", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(createAndAdd)

                Button("作成して追加", action: createAndAdd)
                    .disabled(!canCreate || imageIDs.isEmpty)
            }

            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("閉じる") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 400)
    }

    private func add(to collection: CollectionRecord) {
        guard !isWorking, !imageIDs.isEmpty else { return }
        isWorking = true

        Task {
            let result = await library.addImages(imageIDs, to: collection)
            isWorking = false
            finish(result)
        }
    }

    private func createAndAdd() {
        guard canCreate, !imageIDs.isEmpty else { return }
        isWorking = true

        Task {
            guard let collection = await library.createCollection(name: newName) else {
                isWorking = false
                message = "コレクションを作成できませんでした。"
                return
            }
            let result = await library.addImages(imageIDs, to: collection)
            isWorking = false
            finish(result)
        }
    }

    private func finish(_ result: CollectionAddResult?) {
        guard let result else { return }
        if result.added > 0 {
            dismiss()
        } else {
            message = "選択した画像は既にこのコレクションに含まれています。"
        }
    }
}

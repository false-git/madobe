import SwiftUI

struct TagEditorView: View {
    let imageID: Int64
    let focusTrigger: Int
    var autoFocus = false

    @Environment(LibraryStore.self) private var library

    @State private var tags: [TagRecord] = []
    @State private var newTagName = ""
    @FocusState private var fieldFocused: Bool

    private var trimmedName: String {
        newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if tags.isEmpty {
                Text("タグなし")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(tags) { tag in
                if let tagID = tag.id {
                    HStack(spacing: 6) {
                        Label(tag.name, systemImage: "tag")
                            .font(.callout)
                            .lineLimit(1)
                        Spacer()
                        Button {
                            Task {
                                await library.removeTag(tagID: tagID, from: imageID)
                                await load()
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("タグを外す")
                    }
                }
            }

            HStack(spacing: 6) {
                TextField("タグを追加", text: $newTagName)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .onSubmit {
                        addTag()
                    }

                Button("追加") {
                    addTag()
                }
                .disabled(trimmedName.isEmpty)
            }
        }
        .task(id: "\(imageID)-\(library.tagsRevision)") {
            await load()
        }
        .onChange(of: focusTrigger) { _, _ in
            fieldFocused = true
        }
        .onAppear {
            if autoFocus {
                fieldFocused = true
            }
        }
    }

    private func load() async {
        tags = await library.tags(for: imageID)
    }

    private func addTag() {
        let name = trimmedName
        guard !name.isEmpty else { return }

        Task {
            await library.addTag(name: name, to: imageID)
            newTagName = ""
            await load()
        }
    }
}

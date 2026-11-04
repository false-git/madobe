import SwiftUI

struct CollectionNameSheet: View {
    let title: String
    let saveTitle: String
    let existingNames: [String]
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @FocusState private var isNameFocused: Bool

    init(
        title: String,
        initialName: String = "",
        saveTitle: String = "保存",
        existingNames: [String],
        onSave: @escaping (String) -> Void
    ) {
        self.title = title
        self.saveTitle = saveTitle
        self.existingNames = existingNames
        self.onSave = onSave
        _name = State(initialValue: initialName)
    }

    private var normalizedName: String {
        PathNormalizer.collectionName(name)
    }

    private var validationMessage: String? {
        if normalizedName.isEmpty {
            return "名前を入力してください。"
        }
        if existingNames.contains(normalizedName) {
            return "同じ名前のコレクションがあります。"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            TextField("コレクション名", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isNameFocused)
                .onSubmit(save)

            if let validationMessage {
                Text(validationMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("キャンセル") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(saveTitle, action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationMessage != nil)
            }
        }
        .padding(16)
        .frame(width: 340)
        .onAppear {
            isNameFocused = true
        }
    }

    private func save() {
        guard validationMessage == nil else { return }
        onSave(normalizedName)
        dismiss()
    }
}

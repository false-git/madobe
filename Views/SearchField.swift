import SwiftUI

struct SearchField: View {
    @Environment(LibraryStore.self) private var library
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField(
                "プロンプトを検索",
                text: Binding(
                    get: { library.query.searchText },
                    set: { library.setSearchText($0) }
                )
            )
            .textFieldStyle(.plain)
            .focused($isFocused)
            .onSubmit {
                library.applySearchTextNow()
            }

            if !library.query.searchText.isEmpty {
                Button {
                    library.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("検索をクリア")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .frame(minWidth: 160, idealWidth: 220, maxWidth: 320)
        .onChange(of: library.searchFocusRequest) { _, _ in
            isFocused = true
        }
        .onExitCommand {
            library.clearSearch()
        }
    }
}

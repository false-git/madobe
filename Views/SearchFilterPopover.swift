import SwiftUI

struct SearchFilterButton: View {
    @Environment(LibraryStore.self) private var library
    @State private var showsPopover = false

    var body: some View {
        Button {
            showsPopover.toggle()
        } label: {
            Label("検索条件", systemImage: "line.3.horizontal.decrease.circle")
        }
        .help("検索条件")
        .overlay(alignment: .topTrailing) {
            if library.query.structuredFilterCount > 0 {
                Text("\(library.query.structuredFilterCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .background(Color.accentColor, in: Capsule())
                    .offset(x: 4, y: -4)
            }
        }
        .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
            SearchFilterPopover()
        }
    }
}

private struct SearchFilterPopover: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var model = ""
    @State private var seedText = ""
    @State private var loraName = ""
    @State private var minimumRating = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("検索条件")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("モデル（完全一致）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    TextField("例: example_model", text: $model)
                        .textFieldStyle(.roundedBorder)
                    Menu {
                        if library.modelSuggestions.isEmpty {
                            Text("候補なし")
                        } else {
                            ForEach(library.modelSuggestions.prefix(50), id: \.self) { value in
                                Button(value) {
                                    model = value
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("モデル候補")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Seed（完全一致）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("例: 1234567890", text: $seedText)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("LoRA名（部分一致）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("例: my_char", text: $loraName)
                    .textFieldStyle(.roundedBorder)
            }

            Picker("最低★", selection: $minimumRating) {
                Text("指定なし").tag(0)
                ForEach(1...5, id: \.self) { rating in
                    Text("★\(rating)以上").tag(rating)
                }
            }
            .pickerStyle(.menu)

            HStack {
                Button("クリア") {
                    library.clearSearch()
                    dismiss()
                }

                Spacer()

                Button("適用") {
                    let seed = Int64(seedText.trimmingCharacters(in: .whitespaces))
                    library.applySearchFilters(
                        model: model,
                        seed: seed,
                        loraName: loraName,
                        minimumRating: minimumRating
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            model = library.query.model ?? ""
            seedText = library.query.seed.map(String.init) ?? ""
            loraName = library.query.loraName ?? ""
            minimumRating = library.query.minimumRating ?? 0
            Task { await library.refreshModels() }
        }
    }
}

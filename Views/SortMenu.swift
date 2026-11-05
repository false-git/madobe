import SwiftUI

struct SortMenu: View {
    @Environment(LibraryStore.self) private var library
    @Environment(SlideshowController.self) private var slideshow

    var body: some View {
        Menu {
            Picker(
                "並び替え",
                selection: Binding(
                    get: { library.sortOrder },
                    set: { order in
                        if slideshow.isActive {
                            slideshow.stop()
                        }
                        library.setSortOrder(order)
                    }
                )
            ) {
                ForEach(library.availableSortOrders, id: \.self) { order in
                    Text(order.label).tag(order)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(library.sortOrder.label, systemImage: "arrow.up.arrow.down")
        }
        .disabled(!library.isSortEnabled)
        .help(library.isSortEnabled
            ? "並び替え"
            : "この一覧では専用の順序を使います")
    }
}

extension LibrarySortOrder {
    var label: String {
        switch self {
        case .manual:
            return "手動"
        case .fileName:
            return "ファイル名"
        case .addedAt:
            return "追加日時（新しい順）"
        case .addedAtAscending:
            return "追加日時（古い順）"
        case .fileDate:
            return "ファイル日時（新しい順）"
        case .fileDateAscending:
            return "ファイル日時（古い順）"
        case .rating:
            return "★"
        case .random:
            return "ランダム"
        }
    }
}

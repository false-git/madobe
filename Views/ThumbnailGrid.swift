import SwiftUI

struct ThumbnailGrid: View {
    let urls: [URL]
    let cellWidth: CGFloat
    let onOpen: (Int) -> Void

    @Environment(\.displayScale) private var displayScale

    private let spacing: CGFloat = 6

    private var longEdge: ThumbnailSize {
        ThumbnailSize.bestFit(forPixelSize: cellWidth * displayScale)
    }

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: [
                    GridItem(.adaptive(minimum: cellWidth, maximum: cellWidth), spacing: spacing),
                ],
                alignment: .center,
                spacing: spacing
            ) {
                ForEach(urls.indices, id: \.self) { index in
                    ThumbnailCell(url: urls[index], cellWidth: cellWidth, longEdge: longEdge)
                        .onTapGesture {
                            onOpen(index)
                        }
                }
            }
            .padding(8)
        }
    }
}

import SwiftUI

struct ThumbnailGrid: View {
    let urls: [URL]
    let cellWidth: CGFloat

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
                ForEach(urls, id: \.self) { url in
                    ThumbnailCell(url: url, cellWidth: cellWidth, longEdge: longEdge)
                }
            }
            .padding(8)
        }
    }
}

import AppKit
import SwiftUI

struct ThumbnailCell: View {
    let url: URL
    let cellWidth: CGFloat
    let longEdge: ThumbnailSize

    @State private var image: NSImage?
    @State private var didFail = false

    private struct Request: Equatable {
        let url: URL
        let longEdge: ThumbnailSize
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(2)
            } else if didFail {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: cellWidth, height: cellWidth)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .task(id: Request(url: url, longEdge: longEdge)) {
            let start = ContinuousClock.now
            let interval = PerformanceLog.signposter.beginInterval("thumbnail.load")
            defer {
                PerformanceLog.signposter.endInterval("thumbnail.load", interval)
                if PerformanceLog.isEnabled {
                    let milliseconds = PerformanceLog.milliseconds(start.duration(to: .now))
                    PerformanceLog.logger.info(
                        "thumbnail.load \(milliseconds, privacy: .public)ms \(url.lastPathComponent, privacy: .public)"
                    )
                }
            }

            didFail = false

            guard let data = await ThumbnailStore.shared.thumbnailData(for: url, size: longEdge),
                  let loaded = NSImage(data: data) else {
                didFail = true
                return
            }
            image = loaded
        }
        .help(url.lastPathComponent)
    }
}

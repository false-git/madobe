import AppKit
import SwiftUI

struct ThumbnailCell: View {
    let item: LibraryItem
    let cellWidth: CGFloat
    let longEdge: ThumbnailSize
    let isSourceAvailable: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void

    @State private var image: NSImage?
    @State private var didFail = false

    private struct Request: Equatable {
        let identity: String
        let longEdge: ThumbnailSize
        let isSourceAvailable: Bool
        let isMissing: Bool
        let sourcePath: String?
        let sourceSize: Int64?
        let sourceMTime: Double?
        let mediaType: MediaType
        let durationMS: Int64?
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
                statusPlaceholder
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let badge {
                Image(systemName: badge.name)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(badge.color, in: Circle())
                    .padding(4)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if item.isFavorite || item.rating > 0 {
                HStack(spacing: 4) {
                    if item.rating > 0 {
                        HStack(spacing: 1) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(.yellow)
                            Text("\(item.rating)")
                                .foregroundStyle(.white)
                        }
                    }
                    if item.isFavorite {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(.pink)
                    }
                }
                .font(.caption2)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.45), in: Capsule())
                .padding(4)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if item.mediaType == .video {
                HStack(spacing: 3) {
                    Image(systemName: "play.fill")
                    if let duration = VideoDurationFormatter.string(milliseconds: item.durationMS) {
                        Text(duration)
                            .monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(4)
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.accentColor, lineWidth: 3)
            }
        }
        .frame(width: cellWidth, height: cellWidth)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onOpen()
        }
        .onTapGesture {
            onSelect()
        }
        .task(id: request) {
            image = nil
            didFail = false

            let start = ContinuousClock.now
            let interval = PerformanceLog.signposter.beginInterval("thumbnail.load")
            defer {
                PerformanceLog.signposter.endInterval("thumbnail.load", interval)
                if PerformanceLog.isEnabled {
                    let milliseconds = PerformanceLog.milliseconds(start.duration(to: .now))
                    PerformanceLog.logger.info(
                        "thumbnail.load \(milliseconds, privacy: .public)ms \(item.sha256.prefix(12), privacy: .public)"
                    )
                }
            }

            let sourceURL = isSourceAvailable
                ? item.sourcePath.map { URL(fileURLWithPath: $0, isDirectory: false) }
                : nil

            guard let data = await ThumbnailStore.shared.thumbnailData(
                identity: item.sha256,
                sourceURL: sourceURL,
                sourcePath: item.sourcePath,
                sourceSize: item.sourceSize,
                sourceMTime: item.sourceMTime,
                durationMS: item.durationMS,
                mediaType: item.mediaType,
                size: longEdge,
                isSourceAvailable: isSourceAvailable
            ), let loaded = NSImage(data: data) else {
                didFail = true
                return
            }

            image = loaded
        }
        .help(helpText)
    }

    private var request: Request {
        Request(
            identity: item.sha256,
            longEdge: longEdge,
            isSourceAvailable: isSourceAvailable,
            isMissing: item.isMissing,
            sourcePath: item.sourcePath,
            sourceSize: item.sourceSize,
            sourceMTime: item.sourceMTime,
            mediaType: item.mediaType,
            durationMS: item.durationMS
        )
    }

    private var statusPlaceholder: some View {
        VStack(spacing: 4) {
            Image(systemName: statusIcon)
                .font(.title3)
            if cellWidth >= 120 {
                Text(statusLabel)
                    .font(.caption2)
            }
        }
        .foregroundStyle(.tertiary)
    }

    private var statusIcon: String {
        if item.isMissing {
            return "photo.badge.exclamationmark"
        }
        if !isSourceAvailable {
            return "wifi.slash"
        }
        if item.mediaType == .video {
            return "video"
        }
        return "exclamationmark.triangle"
    }

    private var statusLabel: String {
        if item.isMissing {
            return "実体なし"
        }
        if !isSourceAvailable {
            return "オフライン"
        }
        return "読み込み失敗"
    }

    private var badge: (name: String, color: Color)? {
        if item.isMissing {
            return ("xmark.circle.fill", .red)
        }
        if !isSourceAvailable {
            return ("wifi.slash.circle.fill", .orange)
        }
        return nil
    }

    private var helpText: String {
        var lines = [
            item.sourceFileName ?? "実体なし",
            "\(item.width) × \(item.height)",
        ]
        if item.mediaType == .video {
            lines.append("動画")
            if let duration = VideoDurationFormatter.string(milliseconds: item.durationMS) {
                lines.append("再生時間 \(duration)")
            }
        }
        if item.isMissing {
            lines.append("実体なし")
        } else if !isSourceAvailable {
            lines.append("オフライン")
        }
        return lines.joined(separator: "\n")
    }
}

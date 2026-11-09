import AVFoundation
import Foundation

struct VideoProperties: Sendable, Equatable {
    let width: Int
    let height: Int
    let durationMS: Int64?
    let format: String
}

/// AVFoundationで動画の映像サイズと尺を読む。フレームのデコードはしない。
enum VideoPropertiesReader {
    static func read(url: URL) async -> VideoProperties? {
        let interval = PerformanceLog.signposter.beginInterval("video.properties")
        defer { PerformanceLog.signposter.endInterval("video.properties", interval) }

        let asset = AVURLAsset(url: url)

        do {
            let isPlayable = try await asset.load(.isPlayable)
            guard isPlayable else { return nil }

            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = tracks.first else { return nil }

            let (naturalSize, preferredTransform) = try await track.load(
                .naturalSize,
                .preferredTransform
            )
            let transformed = naturalSize.applying(preferredTransform)
            let width = Int(abs(transformed.width).rounded())
            let height = Int(abs(transformed.height).rounded())
            guard width > 0, height > 0 else { return nil }

            let duration = try await asset.load(.duration)
            let seconds = duration.seconds
            let durationMS: Int64? = seconds.isFinite && seconds > 0
                ? Int64((seconds * 1_000).rounded())
                : nil

            return VideoProperties(
                width: width,
                height: height,
                durationMS: durationMS,
                format: "mp4"
            )
        } catch {
            return nil
        }
    }
}

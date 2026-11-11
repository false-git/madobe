import AVFoundation
import CoreGraphics
import Foundation

/// 動画のポスターフレームを1枚抽出し、サムネイル用JPEGにする。
enum VideoPosterGenerator {
    /// 開始直後の黒フレームを避けるため、総時間の10%（上限1秒）を使う。
    static func posterTimeSeconds(durationMS: Int64?) -> Double {
        guard let durationMS, durationMS > 0 else { return 0 }
        let seconds = Double(durationMS) / 1_000
        return min(1.0, seconds * 0.1)
    }

    static func generateJPEG(
        for url: URL,
        longEdge: Int,
        durationMS: Int64?,
        quality: Double = 0.8
    ) async -> Data? {
        let interval = PerformanceLog.signposter.beginInterval("video.poster")
        defer { PerformanceLog.signposter.endInterval("video.poster", interval) }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: longEdge, height: longEdge)

        let preferredTime = posterTimeSeconds(durationMS: durationMS)
        if let data = await imageData(
            from: generator,
            atSeconds: preferredTime,
            quality: quality
        ) {
            return data
        }

        guard preferredTime > 0 else { return nil }
        return await imageData(from: generator, atSeconds: 0, quality: quality)
    }

    private static func imageData(
        from generator: AVAssetImageGenerator,
        atSeconds seconds: Double,
        quality: Double
    ) async -> Data? {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        do {
            let (image, _) = try await generator.image(at: time)
            return ThumbnailJPEGEncoder.encode(image, quality: quality)
        } catch {
            return nil
        }
    }
}

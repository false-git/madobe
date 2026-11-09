import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Madobe

@Suite("Video poster thumbnails")
struct VideoPosterTests {
    @Test("poster time is 10 percent of the duration, capped at one second")
    func posterTime() {
        #expect(VideoPosterGenerator.posterTimeSeconds(durationMS: nil) == 0)
        #expect(VideoPosterGenerator.posterTimeSeconds(durationMS: 500) == 0.05)
        #expect(VideoPosterGenerator.posterTimeSeconds(durationMS: 5_000) == 0.5)
        #expect(VideoPosterGenerator.posterTimeSeconds(durationMS: 20_000) == 1.0)
        #expect(VideoPosterGenerator.posterTimeSeconds(durationMS: -1) == 0)
    }

    @Test("formats durations for the grid badge")
    func formatsDurations() {
        #expect(VideoDurationFormatter.string(milliseconds: nil) == nil)
        #expect(VideoDurationFormatter.string(milliseconds: 0) == "0:00")
        #expect(VideoDurationFormatter.string(milliseconds: 999) == "0:01")
        #expect(VideoDurationFormatter.string(milliseconds: 59_999) == "1:00")
        #expect(VideoDurationFormatter.string(milliseconds: 60_000) == "1:00")
        #expect(VideoDurationFormatter.string(milliseconds: 3_600_000) == "1:00:00")
        #expect(VideoDurationFormatter.string(milliseconds: 3_661_000) == "1:01:01")
    }

    @Test("generates JPEG posters at both cache sizes")
    func generatesPosters() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-video-poster-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let videoURL = directory.appending(path: "clip.mp4")
        try await TestVideoFactory.writeMP4(
            at: videoURL,
            width: 32,
            height: 18,
            durationSeconds: 0.5
        )

        for size in ThumbnailSize.allCases {
            let data = try #require(
                await VideoPosterGenerator.generateJPEG(
                    for: videoURL,
                    longEdge: size.longEdge,
                    durationMS: 500
                )
            )
            let dimensions = try #require(jpegDimensions(data))
            #expect(max(dimensions.width, dimensions.height) <= size.longEdge)
        }
    }

    @Test("stores video posters in the shared content-hash disk cache")
    func usesSharedDiskCache() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-video-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let videoURL = directory.appending(path: "clip.mp4")
        try await TestVideoFactory.writeMP4(at: videoURL, durationSeconds: 0.5)

        let cacheRoot = directory.appending(path: "cache", directoryHint: .isDirectory)
        let store = ThumbnailStore(disk: ThumbnailDiskCache(cacheRootURL: cacheRoot))
        let identity = "video-poster-sha"

        let generated = await store.thumbnailData(
            identity: identity,
            sourceURL: videoURL,
            sourcePath: videoURL.path,
            sourceSize: nil,
            sourceMTime: nil,
            durationMS: 500,
            mediaType: .video,
            size: .small,
            isSourceAvailable: true
        )
        #expect(generated != nil)

        let cacheURL = cacheRoot
            .appending(path: "thumbs/v2/\(identity.prefix(2))", directoryHint: .isDirectory)
            .appending(path: "\(identity)_256.jpg", directoryHint: .notDirectory)
        #expect(FileManager.default.fileExists(atPath: cacheURL.path))

        let offline = await store.thumbnailData(
            identity: identity,
            sourceURL: nil,
            sourcePath: videoURL.path,
            sourceSize: nil,
            sourceMTime: nil,
            durationMS: 500,
            mediaType: .video,
            size: .small,
            isSourceAvailable: false
        )
        #expect(offline == generated)

        await store.remove(sha256: identity)
        #expect(!FileManager.default.fileExists(atPath: cacheURL.path))
    }

    @Test("returns nil for a broken video")
    func rejectsBrokenVideo() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-broken-video-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let videoURL = directory.appending(path: "broken.mp4")
        try Data("not a video".utf8).write(to: videoURL)

        let poster = await VideoPosterGenerator.generateJPEG(
            for: videoURL,
            longEdge: 256,
            durationMS: 1_000
        )
        #expect(poster == nil)
    }

    private func jpegDimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (width, height)
    }
}

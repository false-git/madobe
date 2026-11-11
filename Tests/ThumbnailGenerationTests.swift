import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Madobe

@Suite("Thumbnail generation")
struct ThumbnailGenerationTests {
    @Test("still generates image thumbnails after sharing the JPEG encoder")
    func generatesImageThumbnail() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-image-thumb-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let imageURL = directory.appending(path: "source.png")
        try TestImageFactory.writePNG(at: imageURL, width: 64, height: 48, red: 0.3)

        let cacheRoot = directory.appending(path: "cache", directoryHint: .isDirectory)
        let store = ThumbnailStore(disk: ThumbnailDiskCache(cacheRootURL: cacheRoot))

        let data = await store.thumbnailData(
            identity: "image-thumb-sha",
            sourceURL: imageURL,
            sourcePath: imageURL.path,
            sourceSize: nil,
            sourceMTime: nil,
            durationMS: nil,
            mediaType: .image,
            size: .small,
            isSourceAvailable: true
        )

        let imageData = try #require(data)
        #expect(jpegDimensions(imageData)?.width == 64)
        #expect(jpegDimensions(imageData)?.height == 48)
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

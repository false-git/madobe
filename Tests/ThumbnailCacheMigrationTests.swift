import Foundation
import Testing
@testable import Madobe

@Suite("Thumbnail cache migration")
struct ThumbnailCacheMigrationTests {
    @Test("moves an M1 legacy thumbnail to the v2 content-hash layout")
    func migratesLegacyThumbnail() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-thumb-migration-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cacheRoot = directory.appending(path: "cache", directoryHint: .isDirectory)
        let sourceURL = directory.appending(path: "source.png")
        try TestImageFactory.writePNG(at: sourceURL, red: 0.4)

        let values = try sourceURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let path = PathNormalizer.filePath(sourceURL)
        let size = Int64(values.fileSize ?? 0)
        let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        let legacyKey = LegacyThumbnailKey.make(path: path, size: size, mtime: mtime)
        let legacyData = Data("legacy-thumbnail".utf8)

        let legacyURL = cacheRoot
            .appending(path: "thumbs", directoryHint: .isDirectory)
            .appending(path: String(legacyKey.prefix(2)), directoryHint: .isDirectory)
            .appending(path: "\(legacyKey)_256.jpg", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(
            at: legacyURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try legacyData.write(to: legacyURL)

        let disk = ThumbnailDiskCache(cacheRootURL: cacheRoot)
        let store = ThumbnailStore(disk: disk)

        let migrated = await store.thumbnailData(
            identity: "sha-migrated",
            sourceURL: sourceURL,
            sourcePath: path,
            sourceSize: size,
            sourceMTime: mtime,
            durationMS: nil,
            mediaType: .image,
            size: .small,
            isSourceAvailable: true
        )

        #expect(migrated == legacyData)
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))

        let v2URL = cacheRoot
            .appending(path: "thumbs/v2/sh/sha-migrated_256.jpg")
        #expect(FileManager.default.fileExists(atPath: v2URL.path))
    }

    @Test("uses the legacy cache even when the source is offline")
    func migratesLegacyThumbnailOffline() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-thumb-offline-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cacheRoot = directory.appending(path: "cache", directoryHint: .isDirectory)
        let legacyKey = LegacyThumbnailKey.make(
            path: "/tmp/offline.png",
            size: 123,
            mtime: 456
        )
        let legacyData = Data("offline-thumbnail".utf8)

        let legacyURL = cacheRoot
            .appending(path: "thumbs", directoryHint: .isDirectory)
            .appending(path: String(legacyKey.prefix(2)), directoryHint: .isDirectory)
            .appending(path: "\(legacyKey)_512.jpg", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(
            at: legacyURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try legacyData.write(to: legacyURL)

        let disk = ThumbnailDiskCache(cacheRootURL: cacheRoot)
        let store = ThumbnailStore(disk: disk)

        let migrated = await store.thumbnailData(
            identity: "sha-offline",
            sourceURL: nil,
            sourcePath: "/tmp/offline.png",
            sourceSize: 123,
            sourceMTime: 456,
            durationMS: nil,
            mediaType: .image,
            size: .large,
            isSourceAvailable: false
        )

        #expect(migrated == legacyData)

        let v2URL = cacheRoot
            .appending(path: "thumbs/v2/sh/sha-offline_512.jpg")
        #expect(FileManager.default.fileExists(atPath: v2URL.path))
    }
}

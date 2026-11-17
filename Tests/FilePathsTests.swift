import Foundation
import Testing
@testable import Madobe

@Suite("Inspector file paths")
struct FilePathsTests {
    @Test("returns every path with live files first and missing marked")
    func fetchesAllPaths() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let folder = try await temporary.database.addFolder(path: folderURL.path)
        let folderID = try #require(folder.id)
        let imageID = try await insertImage(temporary.database, sha256: "paths-image")

        let liveRegistered = folderURL.appending(path: "a.png").path
        let liveUnregistered = folderURL.appending(path: "b-copy.png").path
        let missingPath = folderURL.appending(path: "c.png").path

        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: liveRegistered,
            folderID: folderID
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: liveUnregistered
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: missingPath,
            folderID: folderID
        )
        _ = try await temporary.database.markPathsMissing([missingPath])

        let all = try await temporary.database.fetchFilePaths(imageIDs: [imageID])
        let entries = try #require(all[imageID])
        #expect(entries.map(\.path) == [liveRegistered, liveUnregistered, missingPath])
        #expect(entries.map(\.isMissing) == [false, false, true])

        let live = try await temporary.database.fetchLiveFilePaths(imageIDs: [imageID])
        #expect(live[imageID] == [liveRegistered, liveUnregistered])

        #expect(try await temporary.database.fetchFilePaths(imageIDs: []).isEmpty)
        #expect(try await temporary.database.fetchFilePaths(imageIDs: [9_999])[9_999]?.isEmpty == true)
    }

    @Test("an image with no files returns an empty list")
    func noFiles() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "no-files")
        let paths = try await temporary.database.fetchFilePaths(imageIDs: [imageID])
        #expect(paths[imageID]?.isEmpty == true)
    }

    @Test("inspector falls back to the representative path when the path list is empty")
    func inspectorFallback() {
        let item = LibraryItem(
            imageID: 1,
            sha256: "fallback",
            width: 10,
            height: 10,
            format: "png",
            mediaType: .image,
            durationMS: nil,
            rating: 0,
            isFavorite: false,
            addedAt: "2026-01-01T00:00:00.000Z",
            lastViewedAt: nil,
            viewCount: 0,
            sourceFileID: 1,
            sourcePath: "/photos/gone/a.png",
            sourceFileName: "a.png",
            sourceFolderID: nil,
            sourceSize: 100,
            sourceMTime: 100,
            isMissing: true,
            liveFileCount: 0,
            lastSeenPath: nil
        )

        let resolved = InspectorView.resolvedPaths([], item: item)
        #expect(resolved == [ImageFilePath(path: "/photos/gone/a.png", isMissing: true)])
        #expect(InspectorView.resolvedPaths(
            [ImageFilePath(path: "/photos/live.png", isMissing: false)],
            item: item
        ) == [ImageFilePath(path: "/photos/live.png", isMissing: false)])
    }

    @Test("the store caches paths and invalidates them after a reload")
    @MainActor
    func storeInvalidatesCache() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-file-paths-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let database = try LibraryDatabase(url: databaseURL)
        let folder = try await database.addFolder(path: folderURL.path)
        let folderID = try #require(folder.id)
        let imageID = try await insertImage(database, sha256: "store-paths")
        let pathA = folderURL.appending(path: "a.png").path
        let pathB = folderURL.appending(path: "b.png").path
        _ = try await insertFile(database, imageID: imageID, path: pathA, folderID: folderID)
        _ = try await insertFile(database, imageID: imageID, path: pathB, folderID: folderID)
        try database.pool.close()

        let suiteName = "madobe-file-paths-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(databaseURL: databaseURL, defaults: defaults)
        await store.start()
        defer { try? store.database?.pool.close() }

        let revision = store.dataRevision
        let first = await store.filePaths(for: imageID)
        #expect(first.map(\.path) == [pathA, pathB])
        #expect(first.allSatisfy { !$0.isMissing })

        _ = try await store.database?.markPathsMissing([pathA])

        let cached = await store.filePaths(for: imageID)
        #expect(cached.first(where: { $0.path == pathA })?.isMissing == false)

        await store.reloadItems()
        #expect(store.dataRevision > revision)

        let refreshed = await store.filePaths(for: imageID)
        #expect(refreshed.first(where: { $0.path == pathA })?.isMissing == true)
        #expect(refreshed.first(where: { $0.path == pathB })?.isMissing == false)
    }
}

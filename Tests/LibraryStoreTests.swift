import Foundation
import Testing
@testable import Madobe

@Suite("Library store")
struct LibraryStoreTests {
    @Test("opens a database and loads registered folders")
    @MainActor
    func opensDatabaseAndLoadsFolders() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let databaseURL = directory
            .appending(path: "nested", directoryHint: .isDirectory)
            .appending(path: "library.sqlite")

        let store = LibraryStore(databaseURL: databaseURL)
        #expect(store.openError == nil)
        #expect(store.database != nil)
        #expect(store.service != nil)
        #expect(FileManager.default.fileExists(atPath: databaseURL.path))

        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        _ = try await store.database?.addFolder(path: folderURL.path)

        await store.start()

        #expect(store.folders.count == 1)
        #expect(store.items.isEmpty)
        #expect(store.openError == nil)

        try? store.database?.pool.close()
    }

    @Test("an offline folder keeps items but makes their source unavailable")
    @MainActor
    func offlineFolderKeepsItems() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-offline-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let database = try LibraryDatabase(url: databaseURL)
        let folder = try await database.addFolder(path: folderURL.path)
        let folderIDOptional = folder.id
        let folderID = try #require(folderIDOptional)

        let imageID = try await insertImage(database, sha256: "offline-image")
        _ = try await insertFile(
            database,
            imageID: imageID,
            path: folderURL.appending(path: "a.png").path,
            folderID: folderID
        )
        try database.pool.close()

        let movedURL = directory.appending(path: "moved", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folderURL, to: movedURL)

        let store = LibraryStore(databaseURL: databaseURL)
        await store.start()

        #expect(store.unreachableFolderIDs.contains(folderID))
        let item = try #require(store.items.first)
        #expect(item.isMissing == false)
        #expect(store.isSourceAvailable(item) == false)
        #expect(store.sourceURL(for: item) == nil)

        try? store.database?.pool.close()
    }
}

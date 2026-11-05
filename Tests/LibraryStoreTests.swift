import AppKit
import Foundation
import Testing
@testable import Madobe

@Suite("Library store")
struct LibraryStoreTests {
    @Test("selection bindings update synchronously")
    @MainActor
    func selectionBindingsAreSynchronous() throws {
        let suiteName = "madobe-selection-sync-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(databaseURL: nil, defaults: defaults)

        store.selectFilter(.favorites)
        #expect(store.filter == .favorites)

        store.setSortOrder(.rating)
        #expect(store.sortOrder == .rating)
    }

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

    @Test("creates, renames, fills, and deletes a collection through the store")
    @MainActor
    func collectionLifecycle() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-collection-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let database = try LibraryDatabase(url: databaseURL)
        let folder = try await database.addFolder(path: folderURL.path)
        let folderID = try #require(folder.id)
        let imageA = try await insertImage(database, sha256: "store-collection-a")
        _ = try await insertFile(
            database,
            imageID: imageA,
            path: folderURL.appending(path: "a.png").path,
            folderID: folderID
        )
        try database.pool.close()

        let store = LibraryStore(databaseURL: databaseURL)
        await store.start()
        #expect(store.collections.isEmpty)

        let created = await store.createCollection(name: "  物語  ")
        let collection = try #require(created)
        let collectionID = try #require(collection.id)
        #expect(collection.name == "物語")
        #expect(store.collections.map(\.name) == ["物語"])
        #expect(store.count(for: .collection(collectionID)) == 0)

        let result = await store.addImages([imageA], to: collection)
        #expect(result == CollectionAddResult(added: 1, skipped: 0))
        #expect(store.count(for: .collection(collectionID)) == 1)

        await store.renameCollection(collection, name: "第二幕")
        #expect(store.collections.map(\.name) == ["第二幕"])

        await store.deleteCollection(collection)
        #expect(store.collections.isEmpty)
        #expect(store.count(for: .collection(collectionID)) == 0)

        try? store.database?.pool.close()
    }

    @Test("a collection view uses manual order")
    @MainActor
    func collectionManualOrder() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-order-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let database = try LibraryDatabase(url: databaseURL)
        let folder = try await database.addFolder(path: folderURL.path)
        let folderID = try #require(folder.id)
        let imageA = try await insertImage(database, sha256: "store-order-a")
        let imageB = try await insertImage(database, sha256: "store-order-b")
        _ = try await insertFile(
            database,
            imageID: imageA,
            path: folderURL.appending(path: "a.png").path,
            folderID: folderID
        )
        _ = try await insertFile(
            database,
            imageID: imageB,
            path: folderURL.appending(path: "b.png").path,
            folderID: folderID
        )
        try database.pool.close()

        let store = LibraryStore(databaseURL: databaseURL)
        await store.start()
        let created = await store.createCollection(name: "順序")
        let collection = try #require(created)
        let collectionID = try #require(collection.id)
        _ = await store.addImages([imageB, imageA], to: collection)

        store.filter = .collection(collectionID)
        store.sortOrder = .manual
        await store.reloadItems()

        #expect(store.items.map(\.imageID) == [imageB, imageA])
        #expect(store.count(for: .collection(collectionID)) == 2)

        try? store.database?.pool.close()
    }

    @Test("multiple selection and collection reordering work through the store")
    @MainActor
    func collectionSelectionAndReorder() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-reorder-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let database = try LibraryDatabase(url: databaseURL)
        let folder = try await database.addFolder(path: folderURL.path)
        let folderID = try #require(folder.id)
        var imageIDs: [Int64] = []
        for index in 0..<4 {
            let imageID = try await insertImage(database, sha256: "store-reorder-\(index)")
            imageIDs.append(imageID)
            _ = try await insertFile(
                database,
                imageID: imageID,
                path: folderURL.appending(path: "img\(index).png").path,
                folderID: folderID
            )
        }
        try database.pool.close()

        let store = LibraryStore(databaseURL: databaseURL)
        await store.start()
        let created = await store.createCollection(name: "並べ替え")
        let collection = try #require(created)
        let collectionID = try #require(collection.id)
        _ = await store.addImages(imageIDs, to: collection)

        store.filter = .collection(collectionID)
        store.sortOrder = .manual
        await store.reloadItems()
        #expect(store.items.map(\.imageID) == imageIDs)

        store.select(store.items[1])
        store.select(store.items[3], modifiers: .shift)
        #expect(store.selectedImageIDs == [imageIDs[1], imageIDs[2], imageIDs[3]])
        #expect(store.primarySelectedImageID == imageIDs[3])
        #expect(store.orderedSelectionIDs == [imageIDs[1], imageIDs[2], imageIDs[3]])

        store.select(store.items[0], modifiers: .command)
        #expect(store.selectedImageIDs.count == 4)

        store.select(store.items[3])
        await store.moveImages([imageIDs[3]], toIndex: 0)
        #expect(store.items.map(\.imageID) == [
            imageIDs[3], imageIDs[0], imageIDs[1], imageIDs[2],
        ])
        #expect(store.primarySelectedImageID == imageIDs[3])

        store.select(store.items[2]) // imageIDs[1]
        await store.moveSelectedImages(by: 1)
        #expect(store.items.map(\.imageID) == [
            imageIDs[3], imageIDs[0], imageIDs[2], imageIDs[1],
        ])

        await store.removeImagesFromCurrentCollection([imageIDs[0]])
        #expect(store.items.map(\.imageID) == [
            imageIDs[3], imageIDs[2], imageIDs[1],
        ])
        #expect(store.count(for: .collection(collectionID)) == 3)

        try? store.database?.pool.close()
    }

    @Test("nextCollectionID wraps in sidebar order")
    @MainActor
    func nextCollectionWraps() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-next-collection-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let store = LibraryStore(databaseURL: databaseURL)
        await store.start()

        let createdFirst = await store.createCollection(name: "A")
        let createdSecond = await store.createCollection(name: "B")
        let first = try #require(createdFirst)
        let second = try #require(createdSecond)
        let firstID = try #require(first.id)
        let secondID = try #require(second.id)

        store.filter = .collection(firstID)
        #expect(store.nextCollectionID() == secondID)

        store.filter = .collection(secondID)
        #expect(store.nextCollectionID() == firstID)

        store.filter = .all
        #expect(store.nextCollectionID() == nil)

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

    @Test("unregistering a folder keeps its images available")
    @MainActor
    func unregisteringFolderKeepsItemsAvailable() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-unregister-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let database = try LibraryDatabase(url: databaseURL)
        let folder = try await database.addFolder(path: folderURL.path)
        let folderID = try #require(folder.id)
        let imageID = try await insertImage(database, sha256: "unregister-image")
        _ = try await insertFile(
            database,
            imageID: imageID,
            path: folderURL.appending(path: "a.png").path,
            folderID: folderID
        )
        try database.pool.close()

        let store = LibraryStore(databaseURL: databaseURL)
        await store.start()

        let registered = try #require(store.folders.first)
        await store.removeFolder(registered)

        #expect(store.folders.isEmpty)
        #expect(store.items.map(\.imageID) == [imageID])
        #expect(store.items.first?.isMissing == false)
        #expect(store.items.first?.sourceFolderID == nil)
        #expect(store.count(for: .missing) == 0)
        #expect(store.count(for: .all) == 1)

        let item = try #require(store.items.first)
        #expect(store.isSourceAvailable(item))
        #expect(store.sourceURL(for: item) != nil)

        try? store.database?.pool.close()
    }
}

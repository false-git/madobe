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

    @Test("folder group collapse state persists in defaults")
    @MainActor
    func folderGroupCollapsePersistence() throws {
        let suiteName = "madobe-folder-groups-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(databaseURL: nil, defaults: defaults)
        #expect(store.isFolderGroupExpanded("/data/images"))

        store.toggleFolderGroup("/data/images")
        #expect(!store.isFolderGroupExpanded("/data/images"))
        #expect(
            defaults.stringArray(forKey: AppSettings.folderSidebarCollapsedGroupsKey)
                == ["/data/images"]
        )

        let reloaded = LibraryStore(databaseURL: nil, defaults: defaults)
        #expect(reloaded.collapsedFolderGroupIDs == ["/data/images"])
        #expect(!reloaded.isFolderGroupExpanded("/data/images"))

        reloaded.toggleFolderGroup("/data/images")
        #expect(reloaded.isFolderGroupExpanded("/data/images"))
        #expect(
            defaults.stringArray(forKey: AppSettings.folderSidebarCollapsedGroupsKey)
                == []
        )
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

    @Test("sidebar recents use the 7-day window and 200-item limit")
    @MainActor
    func sidebarRecentLimits() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-recents-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let database = try LibraryDatabase(url: databaseURL)
        let now = Date()
        let old = ISO8601Timestamp.string(
            from: now.addingTimeInterval(-RecentFilterLimits.window - 1)
        )
        let recent = ISO8601Timestamp.string(from: now)

        for index in 0...200 {
            _ = try await insertImage(
                database,
                sha256: String(format: "store-recent-%03d", index),
                addedAt: recent,
                lastViewedAt: recent
            )
        }
        _ = try await insertImage(
            database,
            sha256: "store-recent-old",
            addedAt: old,
            lastViewedAt: old
        )
        try database.pool.close()

        let store = LibraryStore(databaseURL: databaseURL)
        await store.start()
        defer { try? store.database?.pool.close() }

        #expect(store.count(for: .recentlyAdded) == 200)
        #expect(store.count(for: .recentlyViewed) == 200)

        store.filter = .recentlyAdded
        await store.reloadItems()
        #expect(store.items.count == 200)

        store.filter = .recentlyViewed
        await store.reloadItems()
        #expect(store.items.count == 200)
    }

    @Test("sidebar counts cover folders, tags, and collections after start")
    @MainActor
    func sidebarCountsCoverAllSections() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-counts-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderAURL = directory.appending(path: "folder-a", directoryHint: .isDirectory)
        let folderBURL = directory.appending(path: "folder-b", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderAURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderBURL, withIntermediateDirectories: true)

        let database = try LibraryDatabase(url: databaseURL)
        let folderA = try await database.addFolder(path: folderAURL.path)
        let folderB = try await database.addFolder(path: folderBURL.path)
        let folderAID = try #require(folderA.id)
        let folderBID = try #require(folderB.id)

        let recentAddedAt = ISO8601Timestamp.string(from: Date())
        let firstImage = try await insertImage(
            database,
            sha256: "counts-a",
            addedAt: recentAddedAt
        )
        let secondImage = try await insertImage(
            database,
            sha256: "counts-b",
            addedAt: recentAddedAt
        )
        _ = try await insertFile(
            database,
            imageID: firstImage,
            path: folderAURL.appending(path: "a.png").path,
            folderID: folderAID
        )
        _ = try await insertFile(
            database,
            imageID: secondImage,
            path: folderBURL.appending(path: "b.png").path,
            folderID: folderBID
        )

        let tag = try await database.addTag(name: "counts-tag")
        let tagID = try #require(tag.id)
        try await database.attachTag(imageID: firstImage, tagID: tagID)

        let collection = try await database.createCollection(name: "counts-collection")
        let collectionID = try #require(collection.id)
        _ = try await database.addImages([firstImage], toCollection: collectionID)
        try database.pool.close()

        let store = LibraryStore(databaseURL: databaseURL)
        await store.start()
        defer { try? store.database?.pool.close() }

        #expect(store.count(for: .all) == 2)
        #expect(store.count(for: .recentlyAdded) == 2)
        #expect(store.count(for: .folder(folderAID)) == 1)
        #expect(store.count(for: .folder(folderBID)) == 1)
        #expect(store.count(for: .tag(tagID)) == 1)
        #expect(store.count(for: .collection(collectionID)) == 1)
    }

    @Test("purge through the store deletes missing images and refreshes counts")
    @MainActor
    func purgesMissingThroughStore() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-store-purge-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let database = try LibraryDatabase(url: databaseURL)
        let folder = try await database.addFolder(path: folderURL.path)
        let folderID = try #require(folder.id)

        let missingImage = try await insertImage(database, sha256: "store-purge-missing")
        _ = try await insertFile(
            database,
            imageID: missingImage,
            path: folderURL.appending(path: "missing.png").path,
            folderID: folderID,
            isMissing: true
        )

        let liveImage = try await insertImage(database, sha256: "store-purge-live")
        let livePath = folderURL.appending(path: "live.png").path
        try Data("image".utf8).write(to: URL(fileURLWithPath: livePath))
        _ = try await insertFile(
            database,
            imageID: liveImage,
            path: livePath,
            folderID: folderID
        )
        try database.pool.close()

        let store = LibraryStore(databaseURL: databaseURL)
        await store.start()
        defer { try? store.database?.pool.close() }

        store.beginMissingPurge()
        var readyPlan: MissingPurgePlan?
        for _ in 0..<200 {
            if case .ready(let plan) = store.purgeState {
                readyPlan = plan
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        let plan = try #require(readyPlan)
        #expect(plan.targets.map(\.imageID) == [missingImage])

        let succeeded = await store.executeMissingPurge(plan)
        #expect(succeeded)
        #expect(store.purgeState == .idle)
        #expect(store.count(for: .all) == 1)
        #expect(store.count(for: .missing) == 0)
        #expect(store.items.map(\.imageID) == [liveImage])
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
        let imageURL = folderURL.appending(path: "a.png")
        try Data("image".utf8).write(to: imageURL)
        _ = try await insertFile(
            database,
            imageID: imageID,
            path: imageURL.path,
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

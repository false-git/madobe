import Foundation
import Testing
@testable import Madobe

@Suite("Session shuffle")
struct SessionShuffleTests {
    @Test("returns the same order for the same seed")
    func deterministic() {
        let values = Array(1...20)
        let first = SessionShuffle(seed: 42).shuffled(values)
        let second = SessionShuffle(seed: 42).shuffled(values)
        #expect(first == second)
    }

    @Test("returns a different order for a different seed")
    func differentSeeds() {
        let values = Array(1...20)
        let first = SessionShuffle(seed: 1).shuffled(values)
        let second = SessionShuffle(seed: 2).shuffled(values)
        #expect(first != second)
    }

    @Test("contains every element exactly once")
    func permutation() {
        let values = Array(0..<200)
        let shuffled = SessionShuffle(seed: 7).shuffled(values)
        #expect(shuffled.count == values.count)
        #expect(shuffled.sorted() == values.sorted())
    }

    @Test("handles empty and single-item lists")
    func smallLists() {
        let shuffle = SessionShuffle(seed: 7)
        #expect(shuffle.shuffled([Int]()).isEmpty)
        #expect(shuffle.shuffled([1]) == [1])
    }
}

@Suite("Sort persistence")
struct SortPersistenceTests {
    @Test("persists the library sort and restores per-collection sorts")
    @MainActor
    func persistsSortOrders() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-sort-persist-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let suiteName = "madobe-sort-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let database = try LibraryDatabase(url: databaseURL)
        let folder = try await database.addFolder(path: folderURL.path)
        let folderID = try #require(folder.id)
        var imageIDs: [Int64] = []
        for index in 0..<3 {
            let imageID = try await insertImage(
                database,
                sha256: "sort-persist-\(index)",
                rating: index * 2
            )
            imageIDs.append(imageID)
            _ = try await insertFile(
                database,
                imageID: imageID,
                path: folderURL.appending(path: "img\(index).png").path,
                folderID: folderID,
                mtime: Double(index)
            )
        }
        try database.pool.close()

        let store = LibraryStore(databaseURL: databaseURL, defaults: defaults)
        await store.start()
        #expect(store.sortOrder == .fileName)

        await store.applySortOrder(.rating)
        #expect(store.sortOrder == .rating)
        #expect(store.items.map(\.imageID) == [imageIDs[2], imageIDs[1], imageIDs[0]])
        #expect(defaults.string(forKey: AppSettings.librarySortOrderKey) == "rating")

        let created = await store.createCollection(name: "並び")
        let collection = try #require(created)
        let collectionID = try #require(collection.id)
        store.filter = .collection(collectionID)
        store.sortOrder = .manual
        await store.reloadItems()

        await store.applySortOrder(.fileDate)
        #expect(defaults.dictionary(forKey: AppSettings.collectionSortOrdersKey) != nil)

        await store.applyFilter(.all)
        #expect(store.sortOrder == .rating)

        await store.applyFilter(.collection(collectionID))
        #expect(store.sortOrder == .fileDate)
        #expect(store.availableSortOrders.first == .manual)
        #expect(store.isSortEnabled)

        await store.applyFilter(.recentlyAdded)
        #expect(store.isSortEnabled == false)

        try? store.database?.pool.close()
    }

    @Test("ascending sort values and labels are available")
    func ascendingSortValues() throws {
        #expect(LibrarySortOrder(rawValue: "addedAt") == .addedAt)
        #expect(LibrarySortOrder(rawValue: "addedAtAscending") == .addedAtAscending)
        #expect(LibrarySortOrder(rawValue: "fileDate") == .fileDate)
        #expect(LibrarySortOrder(rawValue: "fileDateAscending") == .fileDateAscending)

        #expect(LibrarySortOrder.addedAt.label == "追加日時（新しい順）")
        #expect(LibrarySortOrder.addedAtAscending.label == "追加日時（古い順）")
        #expect(LibrarySortOrder.fileDate.label == "ファイル日時（新しい順）")
        #expect(LibrarySortOrder.fileDateAscending.label == "ファイル日時（古い順）")
    }

    @Test("existing descending values are restored and ascending values persist")
    @MainActor
    func persistsAscendingSorts() throws {
        let suiteName = "madobe-ascending-sort-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("addedAt", forKey: AppSettings.librarySortOrderKey)
        let store = LibraryStore(databaseURL: nil, defaults: defaults)
        #expect(store.sortOrder == .addedAt)

        store.setSortOrder(.addedAtAscending)
        #expect(store.sortOrder == .addedAtAscending)
        #expect(
            defaults.string(forKey: AppSettings.librarySortOrderKey)
                == "addedAtAscending"
        )

        store.setSortOrder(.fileDateAscending)
        #expect(store.sortOrder == .fileDateAscending)
        #expect(store.availableSortOrders.contains(.addedAtAscending))
        #expect(store.availableSortOrders.contains(.fileDateAscending))

        let reopened = LibraryStore(databaseURL: nil, defaults: defaults)
        #expect(reopened.sortOrder == .fileDateAscending)
    }

    @Test("random sort keeps the same order within a session")
    @MainActor
    func randomSortIsStable() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-sort-random-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let databaseURL = directory.appending(path: "library.sqlite")
        let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let suiteName = "madobe-random-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let database = try LibraryDatabase(url: databaseURL)
        let folder = try await database.addFolder(path: folderURL.path)
        let folderID = try #require(folder.id)
        for index in 0..<10 {
            let imageID = try await insertImage(database, sha256: "random-\(index)")
            _ = try await insertFile(
                database,
                imageID: imageID,
                path: folderURL.appending(path: "img\(index).png").path,
                folderID: folderID
            )
        }
        try database.pool.close()

        let store = LibraryStore(databaseURL: databaseURL, defaults: defaults)
        await store.start()
        await store.applySortOrder(.random)
        let first = store.items.map(\.imageID)

        await store.reloadItems()
        #expect(store.items.map(\.imageID) == first)
        #expect(Set(first).count == 10)

        try? store.database?.pool.close()
    }
}

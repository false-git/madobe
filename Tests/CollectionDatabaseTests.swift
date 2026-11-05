import Foundation
import GRDB
import Testing
@testable import Madobe

@Suite("Collections")
struct CollectionDatabaseTests {
    @Test("creates, renames, and deletes a collection without touching images")
    func createRenameDelete() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageA = try await insertImage(temporary.database, sha256: "collection-a")
        let imageB = try await insertImage(temporary.database, sha256: "collection-b")

        let created = try await temporary.database.createCollection(name: "  物語  ")
        let collectionID = try #require(created.id)
        #expect(created.name == "物語")

        try await temporary.database.renameCollection(id: collectionID, name: " 第二幕 ")
        let collections = try await temporary.database.fetchCollections()
        #expect(collections.map(\.name) == ["第二幕"])

        let result = try await temporary.database.addImages(
            [imageA, imageB],
            toCollection: collectionID
        )
        #expect(result == CollectionAddResult(added: 2, skipped: 0))

        try await temporary.database.deleteCollection(id: collectionID)

        #expect(try await temporary.database.fetchCollections().isEmpty)
        #expect(try await countRows(temporary.database, table: "collection_items") == 0)
        #expect(try await countRows(temporary.database, table: "images") == 2)
    }

    @Test("rejects empty collection names")
    func rejectsEmptyName() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        await #expect(throws: CollectionError.self) {
            try await temporary.database.createCollection(name: "   ")
        }
        let collectionID = try await makeCollection(temporary.database, name: "有効")
        await #expect(throws: CollectionError.self) {
            try await temporary.database.renameCollection(id: collectionID, name: "")
        }
    }

    @Test("adds images in order and skips duplicates")
    func addOrderAndDuplicates() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let a = try await insertImage(temporary.database, sha256: "add-a")
        let b = try await insertImage(temporary.database, sha256: "add-b")
        let c = try await insertImage(temporary.database, sha256: "add-c")
        let collectionID = try await makeCollection(temporary.database, name: "追加")

        let first = try await temporary.database.addImages(
            [a, b, a],
            toCollection: collectionID
        )
        #expect(first == CollectionAddResult(added: 2, skipped: 1))
        #expect(try await itemIDs(temporary.database, collectionID) == [a, b])

        let second = try await temporary.database.addImages(
            [b, c],
            toCollection: collectionID
        )
        #expect(second == CollectionAddResult(added: 1, skipped: 1))
        #expect(try await itemIDs(temporary.database, collectionID) == [a, b, c])
    }

    @Test("fetches a collection in manual order")
    func fetchManualOrder() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let a = try await insertImage(temporary.database, sha256: "manual-a")
        let b = try await insertImage(temporary.database, sha256: "manual-b")
        let c = try await insertImage(temporary.database, sha256: "manual-c")
        let collectionID = try await makeCollection(temporary.database, name: "手動")

        _ = try await temporary.database.addImages(
            [c, a, b],
            toCollection: collectionID
        )

        let items = try await temporary.database.fetchItems(
            filter: .collection(collectionID),
            sort: .manual
        )
        #expect(items.map(\.imageID) == [c, a, b])
        #expect(try await temporary.database.fetchCount(filter: .collection(collectionID)) == 3)

        let fileNamed = try await temporary.database.fetchItems(
            filter: .collection(collectionID),
            sort: .fileName
        )
        // insertImage はファイルを持たないため、名前順はid順にフォールバックする。
        #expect(fileNamed.count == 3)
    }

    @Test("moves one item to the front and to the end")
    func moveSingleItem() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let ids = try await makeImages(temporary.database, prefix: "move-single", count: 5)
        let collectionID = try await makeCollection(temporary.database, name: "移動")
        _ = try await temporary.database.addImages(ids, toCollection: collectionID)

        _ = try await temporary.database.moveImages(
            inCollection: collectionID,
            moving: [ids[4]],
            toIndex: 0
        )
        #expect(try await itemIDs(temporary.database, collectionID) == [
            ids[4], ids[0], ids[1], ids[2], ids[3],
        ])

        _ = try await temporary.database.moveImages(
            inCollection: collectionID,
            moving: [ids[4]],
            toIndex: 99
        )
        #expect(try await itemIDs(temporary.database, collectionID) == [
            ids[0], ids[1], ids[2], ids[3], ids[4],
        ])
    }

    @Test("moves a block and keeps its relative order")
    func moveBlock() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let ids = try await makeImages(temporary.database, prefix: "move-block", count: 5)
        let collectionID = try await makeCollection(temporary.database, name: "ブロック")
        _ = try await temporary.database.addImages(ids, toCollection: collectionID)

        let moved = try await temporary.database.moveImages(
            inCollection: collectionID,
            moving: [ids[1], ids[2]],
            toIndex: 4
        )
        #expect(moved == [ids[0], ids[3], ids[4], ids[1], ids[2]])
        #expect(try await itemIDs(temporary.database, collectionID) == moved)

        let unchanged = try await temporary.database.moveImages(
            inCollection: collectionID,
            moving: [ids[1], ids[2]],
            toIndex: 3
        )
        #expect(unchanged == moved)
    }

    @Test("removing items compacts positions")
    func removeCompactsPositions() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let ids = try await makeImages(temporary.database, prefix: "remove", count: 5)
        let collectionID = try await makeCollection(temporary.database, name: "削除")
        _ = try await temporary.database.addImages(ids, toCollection: collectionID)

        let removed = try await temporary.database.removeImages(
            [ids[1], ids[3]],
            fromCollection: collectionID
        )
        #expect(removed == 2)
        #expect(try await itemIDs(temporary.database, collectionID) == [ids[0], ids[2], ids[4]])
        #expect(try await positions(temporary.database, collectionID) == [0, 1, 2])

        let trailing = try await temporary.database.removeImages(
            [ids[4]],
            fromCollection: collectionID
        )
        #expect(trailing == 1)
        #expect(try await positions(temporary.database, collectionID) == [0, 1])

        let all = try await temporary.database.removeImages(
            [ids[0], ids[2]],
            fromCollection: collectionID
        )
        #expect(all == 2)
        #expect(try await itemIDs(temporary.database, collectionID).isEmpty)
    }

    @Test("counts collections in one query")
    func collectionCounts() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let ids = try await makeImages(temporary.database, prefix: "counts", count: 4)
        let first = try await makeCollection(temporary.database, name: "A")
        let second = try await makeCollection(temporary.database, name: "B")

        _ = try await temporary.database.addImages([ids[0], ids[1]], toCollection: first)
        _ = try await temporary.database.addImages([ids[2]], toCollection: second)

        let counts = try await temporary.database.fetchCollectionCounts()
        #expect(counts[first] == 2)
        #expect(counts[second] == 1)
        #expect(try await temporary.database.fetchCollectionImageIDs(collectionID: first) == [ids[0], ids[1]])
    }
}

@Suite("Sort orders")
struct LibrarySortOrderTests {
    @Test("sorts file names naturally across folders")
    func sortsFileNamesNaturally() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderA = try await insertFolder(temporary.database, path: "/tmp/madobe-sort-a")
        let folderB = try await insertFolder(temporary.database, path: "/tmp/madobe-sort-b")

        let img10 = try await insertImage(temporary.database, sha256: "sort-img10")
        _ = try await insertFile(
            temporary.database,
            imageID: img10,
            path: "/tmp/madobe-sort-a/img10.png",
            folderID: folderA
        )
        let img2 = try await insertImage(temporary.database, sha256: "sort-img2")
        _ = try await insertFile(
            temporary.database,
            imageID: img2,
            path: "/tmp/madobe-sort-b/img2.png",
            folderID: folderB
        )
        let apple = try await insertImage(temporary.database, sha256: "sort-apple")
        _ = try await insertFile(
            temporary.database,
            imageID: apple,
            path: "/tmp/madobe-sort-b/Apple.png",
            folderID: folderB
        )

        let items = try await temporary.database.fetchItems(filter: .all, sort: .fileName)
        #expect(items.map(\.sha256) == ["sort-apple", "sort-img2", "sort-img10"])
    }

    @Test("sorts by added date, file date, and rating")
    func sortsByDatesAndRating() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let older = try await insertImage(
            temporary.database,
            sha256: "date-older",
            rating: 1,
            addedAt: "2026-01-01T00:00:00.000Z"
        )
        _ = try await insertFile(
            temporary.database,
            imageID: older,
            path: "/tmp/madobe-date/older.png",
            mtime: 100
        )
        let newer = try await insertImage(
            temporary.database,
            sha256: "date-newer",
            rating: 5,
            addedAt: "2026-03-01T00:00:00.000Z"
        )
        _ = try await insertFile(
            temporary.database,
            imageID: newer,
            path: "/tmp/madobe-date/newer.png",
            mtime: 300
        )
        let middle = try await insertImage(
            temporary.database,
            sha256: "date-middle",
            rating: 3,
            addedAt: "2026-02-01T00:00:00.000Z"
        )
        _ = try await insertFile(
            temporary.database,
            imageID: middle,
            path: "/tmp/madobe-date/middle.png",
            mtime: 200
        )

        let added = try await temporary.database.fetchItems(filter: .all, sort: .addedAt)
        #expect(added.map(\.sha256) == ["date-newer", "date-middle", "date-older"])

        let addedAscending = try await temporary.database.fetchItems(
            filter: .all,
            sort: .addedAtAscending
        )
        #expect(addedAscending.map(\.sha256) == ["date-older", "date-middle", "date-newer"])

        let fileDate = try await temporary.database.fetchItems(filter: .all, sort: .fileDate)
        #expect(fileDate.map(\.sha256) == ["date-newer", "date-middle", "date-older"])

        let fileDateAscending = try await temporary.database.fetchItems(
            filter: .all,
            sort: .fileDateAscending
        )
        #expect(fileDateAscending.map(\.sha256) == ["date-older", "date-middle", "date-newer"])

        let rating = try await temporary.database.fetchItems(filter: .all, sort: .rating)
        #expect(rating.map(\.sha256) == ["date-newer", "date-middle", "date-older"])
    }

    @Test("ascending date sorts keep a stable id order for ties")
    func ascendingDateSortsAreStable() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let addedAt = "2026-01-01T00:00:00.000Z"
        var imageIDs: [Int64] = []
        for index in 0..<3 {
            let imageID = try await insertImage(
                temporary.database,
                sha256: "tie-\(index)",
                addedAt: addedAt
            )
            imageIDs.append(imageID)
            _ = try await insertFile(
                temporary.database,
                imageID: imageID,
                path: "/tmp/madobe-tie/\(index).png",
                mtime: 100
            )
        }

        let addedAscending = try await temporary.database.fetchItems(
            filter: .all,
            sort: .addedAtAscending
        )
        #expect(addedAscending.map(\.imageID) == imageIDs)

        let fileDateAscending = try await temporary.database.fetchItems(
            filter: .all,
            sort: .fileDateAscending
        )
        #expect(fileDateAscending.map(\.imageID) == [imageIDs[0], imageIDs[1], imageIDs[2]])
    }

    @Test("manual falls back to file name outside collections")
    func manualFallsBack() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let b = try await insertImage(temporary.database, sha256: "fallback-b")
        _ = try await insertFile(
            temporary.database,
            imageID: b,
            path: "/tmp/madobe-fallback/b.png"
        )
        let a = try await insertImage(temporary.database, sha256: "fallback-a")
        _ = try await insertFile(
            temporary.database,
            imageID: a,
            path: "/tmp/madobe-fallback/a.png"
        )

        let items = try await temporary.database.fetchItems(filter: .all, sort: .manual)
        #expect(items.map(\.sha256) == ["fallback-a", "fallback-b"])
    }

    @Test("recently added keeps its dedicated order regardless of sort")
    func recentlyAddedKeepsOrder() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let old = try await insertImage(
            temporary.database,
            sha256: "recent-old",
            rating: 5,
            addedAt: ISO8601Timestamp.string(
                from: referenceDate.addingTimeInterval(-3 * 24 * 3600)
            )
        )
        _ = try await insertFile(temporary.database, imageID: old, path: "/tmp/madobe-recent/a.png")
        let new = try await insertImage(
            temporary.database,
            sha256: "recent-new",
            rating: 0,
            addedAt: ISO8601Timestamp.string(
                from: referenceDate.addingTimeInterval(-1 * 24 * 3600)
            )
        )
        _ = try await insertFile(temporary.database, imageID: new, path: "/tmp/madobe-recent/b.png")

        let items = try await temporary.database.fetchItems(
            filter: .recentlyAdded,
            sort: .rating,
            referenceDate: referenceDate
        )
        #expect(items.map(\.sha256) == ["recent-new", "recent-old"])
    }
}

private func makeCollection(_ database: LibraryDatabase, name: String) async throws -> Int64 {
    let collection = try await database.createCollection(name: name)
    return try #require(collection.id)
}

private func makeImages(
    _ database: LibraryDatabase,
    prefix: String,
    count: Int
) async throws -> [Int64] {
    var ids: [Int64] = []
    for index in 0..<count {
        ids.append(try await insertImage(database, sha256: "\(prefix)-\(index)"))
    }
    return ids
}

private func itemIDs(_ database: LibraryDatabase, _ collectionID: Int64) async throws -> [Int64] {
    try await database.pool.read { db in
        try Int64.fetchAll(
            db,
            sql: "SELECT image_id FROM collection_items WHERE collection_id = ? ORDER BY position ASC",
            arguments: [collectionID]
        )
    }
}

private func positions(_ database: LibraryDatabase, _ collectionID: Int64) async throws -> [Int] {
    try await database.pool.read { db in
        try Int.fetchAll(
            db,
            sql: "SELECT position FROM collection_items WHERE collection_id = ? ORDER BY position ASC",
            arguments: [collectionID]
        )
    }
}

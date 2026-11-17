import Foundation
import Testing
@testable import Madobe

@Suite("Missing file record deletion")
struct MissingFileDeletionTests {
    @Test("deleting a missing record keeps a live representative path")
    func deletesMissingRecordWithLiveRow() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "missing-delete")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "missing-delete-live")
        let livePath = folderURL.appending(path: "live.png").path
        let missingPath = folderURL.appending(path: "missing.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: livePath,
            folderID: folderID
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: missingPath,
            folderID: folderID,
            isMissing: true
        )

        let result = try await temporary.database.deleteMissingFileRecord(
            imageID: imageID,
            path: missingPath
        )

        #expect(result.deleted)
        #expect(result.remainingFileCount == 1)
        #expect(result.lastSeenPath == nil)

        let item = try #require(try await temporary.database.fetchItems(filter: .all).first)
        #expect(item.sourcePath == livePath)
        #expect(item.isMissing == false)
        #expect(item.lastSeenPath == nil)
        #expect(item.liveFileCount == 1)

        let paths = try await temporary.database.fetchFilePaths(imageIDs: [imageID])
        #expect(paths[imageID] == [ImageFilePath(path: livePath, isMissing: false)])
        #expect(try await temporary.database.fetchCount(filter: .folder(folderID)) == 1)
    }

    @Test("deleting the last record keeps the image with last seen path")
    func deletesLastRecord() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "missing-last")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "missing-last")
        let missingPath = folderURL.appending(path: "last.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: missingPath,
            folderID: folderID,
            isMissing: true
        )

        let result = try await temporary.database.deleteMissingFileRecord(
            imageID: imageID,
            path: missingPath
        )

        #expect(result.deleted)
        #expect(result.remainingFileCount == 0)
        #expect(result.lastSeenPath == missingPath)
        #expect(try await countRows(temporary.database, table: "images") == 1)
        #expect(try await countRows(temporary.database, table: "image_files") == 0)

        let item = try #require(try await temporary.database.fetchItems(filter: .all).first)
        #expect(item.isMissing)
        #expect(item.sourcePath == nil)
        #expect(item.lastSeenPath == missingPath)

        let missing = try await temporary.database.fetchItems(filter: .missing)
        #expect(missing.map(\.imageID) == [imageID])
        #expect(try await temporary.database.fetchCount(filter: .folder(folderID)) == 0)
    }

    @Test("deleting one of several missing records keeps the rest")
    func deletesOneOfSeveralMissingRecords() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "missing-multiple")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "missing-multiple")
        let first = folderURL.appending(path: "first.png").path
        let second = folderURL.appending(path: "second.png").path
        for path in [first, second] {
            _ = try await insertFile(
                temporary.database,
                imageID: imageID,
                path: path,
                folderID: folderID,
                isMissing: true
            )
        }

        let result = try await temporary.database.deleteMissingFileRecord(
            imageID: imageID,
            path: first
        )

        #expect(result.deleted)
        #expect(result.remainingFileCount == 1)
        #expect(result.lastSeenPath == nil)

        let item = try #require(try await temporary.database.fetchItems(filter: .all).first)
        #expect(item.isMissing)
        #expect(item.lastSeenPath == nil)
        #expect(item.sourcePath == second)

        let paths = try await temporary.database.fetchFilePaths(imageIDs: [imageID])
        #expect(paths[imageID] == [ImageFilePath(path: second, isMissing: true)])
    }

    @Test("a live record cannot be deleted")
    func rejectsLiveRecord() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "missing-live-reject")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "missing-live-reject")
        let livePath = folderURL.appending(path: "live.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: livePath,
            folderID: folderID
        )

        let result = try await temporary.database.deleteMissingFileRecord(
            imageID: imageID,
            path: livePath
        )

        #expect(result.deleted == false)
        #expect(try await countRows(temporary.database, table: "image_files") == 1)
        let item = try #require(try await temporary.database.fetchItems(filter: .all).first)
        #expect(item.sourcePath == livePath)
        #expect(item.lastSeenPath == nil)
    }

    @Test("a record belonging to another image is rejected")
    func rejectsWrongImageID() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "missing-wrong-image")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageA = try await insertImage(temporary.database, sha256: "missing-wrong-a")
        let imageB = try await insertImage(temporary.database, sha256: "missing-wrong-b")
        let path = folderURL.appending(path: "a.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageA,
            path: path,
            folderID: folderID,
            isMissing: true
        )

        let result = try await temporary.database.deleteMissingFileRecord(
            imageID: imageB,
            path: path
        )

        #expect(result.deleted == false)
        #expect(try await countRows(temporary.database, table: "image_files") == 1)
    }

    @Test("a nonexistent path is rejected")
    func rejectsNonexistentPath() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "missing-nonexistent")
        let result = try await temporary.database.deleteMissingFileRecord(
            imageID: imageID,
            path: "/tmp/madobe-nonexistent/never.png"
        )

        #expect(result.deleted == false)
        #expect(try await countRows(temporary.database, table: "image_files") == 0)
    }

    @Test("deleting a missing record keeps ratings, tags, metadata, and collections")
    func preservesImageData() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "missing-preserve")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(
            temporary.database,
            sha256: "missing-preserve",
            rating: 4
        )
        let missingPath = folderURL.appending(path: "gone.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: missingPath,
            folderID: folderID,
            isMissing: true
        )

        let tagID = try await insertTag(temporary.database, name: "keep-tag")
        try await attachTag(temporary.database, imageID: imageID, tagID: tagID)

        let collection = try await temporary.database.createCollection(name: "keep-collection")
        let collectionID = try #require(collection.id)
        _ = try await temporary.database.addImages([imageID], toCollection: collectionID)

        _ = try await temporary.database.updateMetadata([
            MetadataUpdate(
                imageID: imageID,
                metadata: ParsedMetadata(
                    prompt: "keep prompt",
                    model: "keep model",
                    rawParameters: "keep"
                ),
                state: .parsed
            ),
        ])

        let collectionCountBefore = try await temporary.database.fetchCount(
            filter: .collection(collectionID)
        )

        let result = try await temporary.database.deleteMissingFileRecord(
            imageID: imageID,
            path: missingPath
        )

        #expect(result.deleted)
        #expect(try await fetchRating(temporary.database, imageID: imageID) == 4)
        #expect(try await fetchTagNames(temporary.database, imageID: imageID) == ["keep-tag"])
        #expect(try await temporary.database.fetchCount(
            filter: .collection(collectionID)
        ) == collectionCountBefore)

        let metadata = try #require(
            try await temporary.database.fetchMetadata(imageID: imageID)
        )
        #expect(metadata.prompt == "keep prompt")
        #expect(metadata.model == "keep model")
        #expect(metadata.rawParameters == "keep")
    }
}

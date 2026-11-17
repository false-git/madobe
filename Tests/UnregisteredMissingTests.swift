import Foundation
import Testing
@testable import Madobe

@Suite("Unregistered missing confirmation")
struct UnregisteredMissingTests {
    @Test("a missing parent confirms the unregistered row as missing")
    func confirmsMissingParent() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "unregistered-missing")
        let path = temporary.directory
            .appending(path: "gone/a.png")
            .path
        _ = try await insertFile(temporary.database, imageID: imageID, path: path)

        let engine = UnregisteredMissingEngine(database: temporary.database, batchSize: 10)
        let stats = try await engine.run()

        #expect(stats.checked == 1)
        #expect(stats.confirmedMissing == 1)
        #expect(stats.updated == 1)
        #expect(try await fetchMissing(temporary.database, filePath: path) == true)

        let missing = try await temporary.database.fetchItems(filter: .missing)
        #expect(missing.map(\.imageID) == [imageID])
    }

    @Test("an existing file stays available")
    func keepsExistingFile() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "unregistered-present")
        let path = temporary.directory.appending(path: "present.png").path
        try Data("present".utf8).write(to: URL(fileURLWithPath: path))
        _ = try await insertFile(temporary.database, imageID: imageID, path: path)

        let engine = UnregisteredMissingEngine(database: temporary.database, batchSize: 10)
        let stats = try await engine.run()

        #expect(stats.checked == 1)
        #expect(stats.updated == 0)
        #expect(stats.present == 1)
        #expect(stats.deferred == 0)
        #expect(try await fetchMissing(temporary.database, filePath: path) == false)
    }

    @Test("an absent file in an existing parent is confirmed missing")
    func confirmsAbsentInExistingParent() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "unregistered-absent")
        let parent = temporary.directory.appending(path: "exists", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let path = parent.appending(path: "gone.png").path
        _ = try await insertFile(temporary.database, imageID: imageID, path: path)

        let engine = UnregisteredMissingEngine(database: temporary.database)
        let stats = try await engine.run()

        #expect(stats.updated == 1)
        #expect(try await fetchMissing(temporary.database, filePath: path) == true)
    }

    @Test("an unreachable volume is deferred")
    func defersUnreachableVolume() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "unregistered-unmounted")
        let path = "/Volumes/madobe-unmounted-\(UUID().uuidString)/a.png"
        _ = try await insertFile(temporary.database, imageID: imageID, path: path)

        let engine = UnregisteredMissingEngine(database: temporary.database)
        let stats = try await engine.run()

        #expect(stats.checked == 1)
        #expect(stats.updated == 0)
        #expect(stats.deferred == 1)
        #expect(try await fetchMissing(temporary.database, filePath: path) == false)
    }

    @Test("registered rows are not touched")
    func ignoresRegisteredRows() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "registered")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "unregistered-registered")
        let path = folderURL.appending(path: "gone/a.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: path,
            folderID: folderID
        )

        let engine = UnregisteredMissingEngine(database: temporary.database)
        let stats = try await engine.run()

        #expect(stats.checked == 0)
        #expect(stats.updated == 0)
        #expect(try await fetchMissing(temporary.database, filePath: path) == false)
    }

    @Test("only the missing path is marked when another path is present")
    func marksOnlyMissingPath() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "unregistered-partial")
        let presentPath = temporary.directory.appending(path: "present.png").path
        try Data("present".utf8).write(to: URL(fileURLWithPath: presentPath))
        let missingPath = temporary.directory.appending(path: "gone/a.png").path
        _ = try await insertFile(temporary.database, imageID: imageID, path: presentPath)
        _ = try await insertFile(temporary.database, imageID: imageID, path: missingPath)

        let engine = UnregisteredMissingEngine(database: temporary.database)
        let stats = try await engine.run()

        #expect(stats.updated == 1)
        #expect(try await fetchMissing(temporary.database, filePath: missingPath) == true)
        #expect(try await fetchMissing(temporary.database, filePath: presentPath) == false)
        #expect(try await temporary.database.fetchItems(filter: .missing).isEmpty)

        let item = try #require(try await temporary.database.fetchItems(filter: .all).first)
        #expect(item.isMissing == false)
        #expect(item.sourcePath == presentPath)
    }

    private func fetchMissing(
        _ database: LibraryDatabase,
        filePath: String
    ) async throws -> Bool? {
        try await database.pool.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT is_missing FROM image_files WHERE path = ?",
                arguments: [filePath]
            ).map { $0 != 0 }
        }
    }
}

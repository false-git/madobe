import Foundation
import GRDB
import Testing
@testable import Madobe

@Suite("Missing repair")
struct MissingRepairTests {
    @Test("v3 database is backed up and migrated to v4")
    func migratesV3ToV4WithBackup() async throws {
        let directory = try makeTemporaryDirectory(prefix: "madobe-v4-migration")
        defer { try? FileManager.default.removeItem(at: directory) }

        let databaseURL = directory.appending(path: "library.sqlite")
        try makeV3Database(at: databaseURL)

        let backupDirectory = directory.appending(
            path: DatabaseBackup.directoryName,
            directoryHint: .isDirectory
        )
        let database = try LibraryDatabase(
            url: databaseURL,
            backupDirectory: backupDirectory
        )
        defer { try? database.pool.close() }

        let applied = try await database.pool.read { db in
            try Migrations.migrator.appliedIdentifiers(db).sorted()
        }
        #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6"])

        #expect(try await countRows(database, table: "images") == 2)
        #expect(try await countRows(database, table: "image_files") == 2)
        #expect(try await countRows(database, table: "tags") == 1)

        try await database.setAppStateValue("done", forKey: "test-key")
        #expect(try await database.fetchAppStateValue(forKey: "test-key") == "done")
        try await database.removeAppStateValue(forKey: "test-key")
        #expect(try await database.fetchAppStateValue(forKey: "test-key") == nil)

        let backups = try backupFiles(in: backupDirectory)
        #expect(backups.count == 1)
        let backupURL = try #require(backups.first)
        #expect(try integrityCheck(at: backupURL) == "ok")

        try database.pool.close()

        let reopened = try LibraryDatabase(
            url: databaseURL,
            backupDirectory: backupDirectory
        )
        try reopened.pool.close()
        #expect(try backupFiles(in: backupDirectory).count == 1)
    }

    @Test("repairs present files, keeps confirmed missing, and defers unreachable")
    func repairsExistingFilesOnly() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let root = temporary.directory.appending(path: "repair", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let presentPath = root.appending(path: "present.png").path
        let absentPath = root.appending(path: "absent.png").path
        let deferredPath = temporary.directory
            .appending(path: "missing-parent/deferred.png").path
        try Data("image".utf8).write(to: URL(fileURLWithPath: presentPath))

        let imageID = try await insertImage(temporary.database, sha256: "repair-image")
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: presentPath,
            folderID: nil,
            isMissing: true
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: absentPath,
            folderID: nil,
            isMissing: true
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: deferredPath,
            folderID: nil,
            isMissing: true
        )

        let folderURL = try makeFolder(temporary, name: "registered")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let registeredPath = folderURL.appending(path: "registered.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: registeredPath,
            folderID: folderID,
            isMissing: true
        )

        let engine = MissingRepairEngine(database: temporary.database, batchSize: 2)
        let first = try await engine.run()

        #expect(first.checked == 3)
        #expect(first.repaired == 1)
        #expect(first.confirmedMissing == 1)
        #expect(first.deferred == 1)
        #expect(try await fetchIsMissing(temporary.database, path: presentPath) == false)
        #expect(try await fetchIsMissing(temporary.database, path: absentPath) == true)
        #expect(try await fetchIsMissing(temporary.database, path: deferredPath) == true)
        #expect(try await fetchIsMissing(temporary.database, path: registeredPath) == true)
        #expect(try await temporary.database.fetchAppStateValue(
            forKey: MissingRepairEngine.completionKey
        ) == nil)

        // NASがつながった想定で、到達不能だったパスを作る。
        let deferredURL = URL(fileURLWithPath: deferredPath)
        try FileManager.default.createDirectory(
            at: deferredURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("image".utf8).write(to: deferredURL)

        let second = try await engine.run()

        #expect(second.checked == 2)
        #expect(second.repaired == 1)
        #expect(second.confirmedMissing == 1)
        #expect(second.deferred == 0)
        #expect(try await fetchIsMissing(temporary.database, path: deferredPath) == false)
        #expect(try await temporary.database.fetchAppStateValue(
            forKey: MissingRepairEngine.completionKey
        ) != nil)
    }

    @Test("repair never changes a file that belongs to a registered folder")
    func doesNotTouchRegisteredFolders() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "registered")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let path = folderURL.appending(path: "a.png").path
        try Data("image".utf8).write(to: URL(fileURLWithPath: path))

        let imageID = try await insertImage(temporary.database, sha256: "registered-repair")
        let fileID = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: path,
            folderID: folderID,
            isMissing: true
        )

        let changed = try await temporary.database.markMissingRepairFilesPresent([fileID])
        #expect(changed == 0)
        #expect(try await fetchIsMissing(temporary.database, path: path) == true)
    }

    @Test("repair is idempotent when run again after completion")
    func isIdempotent() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let root = temporary.directory.appending(path: "idempotent", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appending(path: "a.png").path
        try Data("image".utf8).write(to: URL(fileURLWithPath: path))

        let imageID = try await insertImage(temporary.database, sha256: "idempotent-repair")
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: path,
            folderID: nil,
            isMissing: true
        )

        let engine = MissingRepairEngine(database: temporary.database, batchSize: 1)
        let first = try await engine.run()
        #expect(first.repaired == 1)

        let second = try await engine.run()
        #expect(second.repaired == 0)
        #expect(second.checked == 0)
        #expect(try await fetchIsMissing(temporary.database, path: path) == false)
    }
}

private func makeTemporaryDirectory(prefix: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func makeV3Database(at url: URL) throws {
    let queue = try DatabaseQueue(path: url.path)
    try Migrations.v3OnlyMigrator.migrate(queue)

    try queue.write { db in
        try db.execute(
            sql: "INSERT INTO folders (path, added_at) VALUES (?, ?)",
            arguments: ["/tmp/madobe-v3-folder", "2026-01-01T00:00:00.000Z"]
        )
        let folderID = db.lastInsertedRowID

        for (sha, name) in [("v3-a", "a.png"), ("v3-b", "b.png")] {
            try db.execute(
                sql: """
                    INSERT INTO images
                      (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                    VALUES (?, 10, 10, 'png', 0, 0, '2026-01-01T00:00:00.000Z', 0)
                    """,
                arguments: [sha]
            )
            let imageID = db.lastInsertedRowID
            let path = "/tmp/madobe-v3-folder/\(name)"
            try db.execute(
                sql: """
                    INSERT INTO image_files
                      (image_id, path, folder_id, file_name, size, mtime,
                       is_missing, sort_key, name_sort_key)
                    VALUES (?, ?, ?, ?, 100, 100, 0, ?, ?)
                    """,
                arguments: [
                    imageID, path, folderID, name,
                    SortKey.make(from: path), SortKey.make(fromName: name),
                ]
            )
        }

        try db.execute(sql: "INSERT INTO tags (name) VALUES ('v3-tag')")
    }

    try queue.close()
}

private func fetchIsMissing(_ database: LibraryDatabase, path: String) async throws -> Bool? {
    try await database.pool.read { db in
        guard let value = try Int.fetchOne(
            db,
            sql: "SELECT is_missing FROM image_files WHERE path = ?",
            arguments: [path]
        ) else {
            return nil
        }
        return value != 0
    }
}

private func backupFiles(in directory: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil
    )
    .filter { $0.lastPathComponent.hasPrefix("library-") && $0.pathExtension == "sqlite" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

private func integrityCheck(at url: URL) throws -> String? {
    let queue = try DatabaseQueue(path: url.path)
    defer { try? queue.close() }
    return try queue.read { db in
        try String.fetchOne(db, sql: "PRAGMA integrity_check")
    }
}

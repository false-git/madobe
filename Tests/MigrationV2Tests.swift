import Foundation
import GRDB
import Testing
@testable import Madobe

@Suite("v2 migration and backup")
struct MigrationV2Tests {
    @Test("backs up a v1 database before migrating and preserves its data")
    func migratesV1WithBackup() async throws {
        let directory = try makeTemporaryDirectory(prefix: "madobe-v2-migration")
        defer { try? FileManager.default.removeItem(at: directory) }

        let databaseURL = directory.appending(path: "library.sqlite")
        try makeV1Database(at: databaseURL)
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

        #expect(try await countRows(database, table: "images") == 3)
        #expect(try await countRows(database, table: "image_files") == 3)
        #expect(try await countRows(database, table: "tags") == 1)
        #expect(try await countRows(database, table: "image_tags") == 1)

        let nameOrder = try await database.pool.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT file_name FROM image_files ORDER BY name_sort_key ASC"
            )
        }
        #expect(nameOrder == ["a.png", "img2.png", "img10.png"])

        let items = try await database.fetchItems(filter: .all, sort: .fileName)
        #expect(items.map(\.sha256) == ["v1-a", "v1-img2", "v1-img10"])

        let backups = try backupFiles(in: backupDirectory)
        #expect(backups.count == 1)
        let backupURL = try #require(backups.first)
        #expect(try integrityCheck(at: backupURL) == "ok")

        try database.pool.close()

        // v2適用済みのDBを開き直してもバックアップは増えない。
        let reopened = try LibraryDatabase(
            url: databaseURL,
            backupDirectory: backupDirectory
        )
        try reopened.pool.close()
        #expect(try backupFiles(in: backupDirectory).count == 1)
    }

    @Test("keeps only the latest three backups")
    func prunesOldBackups() async throws {
        let directory = try makeTemporaryDirectory(prefix: "madobe-v2-retention")
        defer { try? FileManager.default.removeItem(at: directory) }

        let backupDirectory = directory.appending(
            path: DatabaseBackup.directoryName,
            directoryHint: .isDirectory
        )

        for index in 0..<4 {
            let databaseDirectory = directory.appending(
                path: "db-\(index)",
                directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(
                at: databaseDirectory,
                withIntermediateDirectories: true
            )
            let databaseURL = databaseDirectory.appending(path: "library.sqlite")
            try makeV1Database(at: databaseURL)
            let database = try LibraryDatabase(
                url: databaseURL,
                backupDirectory: backupDirectory
            )
            try database.pool.close()
        }

        #expect(try backupFiles(in: backupDirectory).count == DatabaseBackup.retentionCount)
    }

    @Test("aborts the migration when the backup cannot be created")
    func abortsWhenBackupFails() async throws {
        let directory = try makeTemporaryDirectory(prefix: "madobe-v2-backup-failure")
        defer { try? FileManager.default.removeItem(at: directory) }

        let databaseURL = directory.appending(path: "library.sqlite")
        try makeV1Database(at: databaseURL)

        // バックアップ先のパスにファイルを置き、ディレクトリ作成を失敗させる。
        let backupPath = directory.appending(path: DatabaseBackup.directoryName)
        try Data("not a directory".utf8).write(to: backupPath)

        #expect(throws: DatabaseBackupError.self) {
            _ = try LibraryDatabase(url: databaseURL, backupDirectory: backupPath)
        }

        let queue = try DatabaseQueue(path: databaseURL.path)
        let applied = try await queue.read { db in
            try Migrations.migrator.appliedIdentifiers(db)
        }
        try queue.close()
        #expect(applied == ["v1"])
    }
}

private func makeTemporaryDirectory(prefix: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func makeV1Database(at url: URL) throws {
    let queue = try DatabaseQueue(path: url.path)
    try Migrations.v1OnlyMigrator.migrate(queue)

    try queue.write { db in
        try db.execute(
            sql: "INSERT INTO folders (path, added_at) VALUES (?, ?)",
            arguments: ["/tmp/madobe-v1-folder", "2026-01-01T00:00:00.000Z"]
        )
        let folderID = db.lastInsertedRowID

        let images: [(String, String, Int64)] = [
            ("v1-img10", "img10.png", 300),
            ("v1-img2", "img2.png", 200),
            ("v1-a", "a.png", 100),
        ]

        for (sha, name, mtime) in images {
            try db.execute(
                sql: """
                    INSERT INTO images
                      (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                    VALUES (?, 10, 10, 'png', 0, 0, '2026-01-01T00:00:00.000Z', 0)
                    """,
                arguments: [sha]
            )
            let imageID = db.lastInsertedRowID
            let path = "/tmp/madobe-v1-folder/\(name)"
            try db.execute(
                sql: """
                    INSERT INTO image_files
                      (image_id, path, folder_id, file_name, size, mtime, is_missing, sort_key)
                    VALUES (?, ?, ?, ?, 100, ?, 0, ?)
                    """,
                arguments: [imageID, path, folderID, name, mtime, SortKey.make(from: path)]
            )
        }

        try db.execute(sql: "INSERT INTO tags (name) VALUES ('v1-tag')")
        let tagID = db.lastInsertedRowID
        let imageID = try Int64.fetchOne(db, sql: "SELECT id FROM images ORDER BY id LIMIT 1") ?? 0
        try db.execute(
            sql: "INSERT INTO image_tags (image_id, tag_id) VALUES (?, ?)",
            arguments: [imageID, tagID]
        )
    }

    try queue.close()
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

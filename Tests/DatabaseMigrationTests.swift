import Foundation
import GRDB
import Testing
@testable import Madobe

@Suite("Database migrations")
struct DatabaseMigrationTests {
    @Test("current migrations create the schema and indexes")
    func createsSchema() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let tables = try await temporary.database.pool.read { db in
            try String.fetchAll(db, sql: """
                SELECT name
                FROM sqlite_master
                WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                ORDER BY name
                """)
        }
        #expect(Set(tables).isSuperset(of: [
            "folders", "images", "image_files", "tags", "image_tags",
            "collections", "collection_items", "grdb_migrations", "images_fts",
            "app_state",
        ]))

        let indexes = try await temporary.database.pool.read { db in
            try String.fetchAll(db, sql: """
                SELECT name
                FROM sqlite_master
                WHERE type = 'index' AND name LIKE 'idx_%'
                ORDER BY name
                """)
        }
        #expect(Set(indexes).isSuperset(of: [
            "idx_image_files_image",
            "idx_image_files_folder",
            "idx_image_files_sort",
            "idx_image_files_name_sort",
            "idx_images_rating",
            "idx_images_favorite",
            "idx_images_added",
            "idx_images_last_viewed",
            "idx_image_tags_tag",
            "idx_collection_items_position",
            "idx_collection_items_image",
            "idx_collections_name",
            "idx_images_seed",
            "idx_images_model",
            "idx_images_metadata_state",
        ]))

        let nameSortKey = try await temporary.database.pool.read { db in
            try db.columns(in: "image_files").map(\.name)
        }
        #expect(nameSortKey.contains("name_sort_key"))

        let imageColumns = try await temporary.database.pool.read { db in
            try db.columns(in: "images").map(\.name)
        }
        #expect(imageColumns.contains("prompt"))
        #expect(imageColumns.contains("negative_prompt"))
        #expect(imageColumns.contains("seed"))
        #expect(imageColumns.contains("model"))
        #expect(imageColumns.contains("sampler"))
        #expect(imageColumns.contains("steps"))
        #expect(imageColumns.contains("cfg_scale"))
        #expect(imageColumns.contains("loras"))
        #expect(imageColumns.contains("raw_parameters"))
        #expect(imageColumns.contains("metadata_state"))
        #expect(imageColumns.contains("metadata_parser_version"))
        #expect(imageColumns.contains("media_type"))
        #expect(imageColumns.contains("duration_ms"))
        #expect(imageColumns.contains("last_seen_path"))

        let applied = try await temporary.database.pool.read { db in
            try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
        }
        #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6"])
    }

    @Test("v4 database is backed up before v5 and keeps its data")
    func migratesV4ToV5WithBackup() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-v5-migration-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let databaseURL = directory.appending(path: "library.sqlite")
        let queue = try DatabaseQueue(path: databaseURL.path)
        try Migrations.v4OnlyMigrator.migrate(queue)
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO images
                  (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                VALUES ('v4-image', 10, 20, 'png', 3, 1, '2026-01-01T00:00:00.000Z', 2)
                """)
            let imageID = db.lastInsertedRowID
            try db.execute(sql: """
                INSERT INTO image_files
                  (image_id, path, file_name, size, mtime, is_missing, sort_key)
                VALUES (?, '/tmp/v4-image.png', 'v4-image.png', 100, 100, 0, 'v4')
                """, arguments: [imageID])
            try db.execute(sql: "INSERT INTO tags (name) VALUES ('v4-tag')")
            let tagID = db.lastInsertedRowID
            try db.execute(
                sql: "INSERT INTO image_tags (image_id, tag_id) VALUES (?, ?)",
                arguments: [imageID, tagID]
            )
        }
        try queue.close()

        let backupDirectory = directory.appending(
            path: DatabaseBackup.directoryName,
            directoryHint: .isDirectory
        )
        let database = try LibraryDatabase(url: databaseURL, backupDirectory: backupDirectory)
        defer { try? database.pool.close() }

        let applied = try await database.pool.read { db in
            try Migrations.migrator.appliedIdentifiers(db).sorted()
        }
        #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6"])

        let row = try await database.pool.read { db -> (String, Int64?) in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT media_type, duration_ms FROM images WHERE sha256 = 'v4-image'"
            ) else {
                return ("", nil)
            }
            let mediaType: String = row["media_type"]
            let durationMS: Int64? = row["duration_ms"]
            return (mediaType, durationMS)
        }
        #expect(row.0 == "image")
        #expect(row.1 == nil)

        let item = try #require(try await database.fetchItems(filter: .all).first)
        #expect(item.mediaType == .image)
        #expect(item.durationMS == nil)
        #expect(item.rating == 3)
        #expect(item.isFavorite)
        #expect(try await countRows(database, table: "image_tags") == 1)

        let backups = try FileManager.default.contentsOfDirectory(
            at: backupDirectory,
            includingPropertiesForKeys: nil
        )
        #expect(backups.count == 1)
    }

    @Test("v5 database is backed up before v6 and keeps its data")
    func migratesV5ToV6WithBackup() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-v6-migration-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let databaseURL = directory.appending(path: "library.sqlite")
        let queue = try DatabaseQueue(path: databaseURL.path)
        try Migrations.v5OnlyMigrator.migrate(queue)
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO images
                  (sha256, width, height, format, media_type, duration_ms,
                   rating, is_favorite, added_at, view_count)
                VALUES ('v5-video', 1280, 720, 'mp4', 'video', 3000,
                        4, 1, '2026-01-01T00:00:00.000Z', 3)
                """)
            let imageID = db.lastInsertedRowID
            try db.execute(sql: """
                INSERT INTO image_files
                  (image_id, path, file_name, size, mtime, is_missing,
                   sort_key, name_sort_key)
                VALUES (?, '/tmp/v5-video.mp4', 'v5-video.mp4', 100, 100, 0,
                        'v5', 'v5')
                """, arguments: [imageID])
            try db.execute(sql: "INSERT INTO tags (name) VALUES ('v5-tag')")
            let tagID = db.lastInsertedRowID
            try db.execute(
                sql: "INSERT INTO image_tags (image_id, tag_id) VALUES (?, ?)",
                arguments: [imageID, tagID]
            )
            try db.execute(sql: """
                INSERT INTO collections (name, created_at)
                VALUES ('v5-collection', '2026-01-01T00:00:00.000Z')
                """)
            let collectionID = db.lastInsertedRowID
            try db.execute(sql: """
                INSERT INTO collection_items
                  (collection_id, image_id, position, added_at)
                VALUES (?, ?, 0, '2026-01-01T00:00:00.000Z')
                """, arguments: [collectionID, imageID])
        }
        try queue.close()

        let backupDirectory = directory.appending(
            path: DatabaseBackup.directoryName,
            directoryHint: .isDirectory
        )
        let database = try LibraryDatabase(url: databaseURL, backupDirectory: backupDirectory)
        defer { try? database.pool.close() }

        let applied = try await database.pool.read { db in
            try Migrations.migrator.appliedIdentifiers(db).sorted()
        }
        #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6"])

        let lastSeenPath = try await database.pool.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT last_seen_path FROM images WHERE sha256 = 'v5-video'"
            )
        }
        #expect(lastSeenPath == nil)

        let item = try #require(try await database.fetchItems(filter: .all).first)
        #expect(item.mediaType == .video)
        #expect(item.durationMS == 3000)
        #expect(item.rating == 4)
        #expect(item.isFavorite)
        #expect(item.lastSeenPath == nil)
        #expect(try await countRows(database, table: "image_tags") == 1)
        #expect(try await countRows(database, table: "collection_items") == 1)

        let backups = try FileManager.default.contentsOfDirectory(
            at: backupDirectory,
            includingPropertiesForKeys: nil
        )
        #expect(backups.count == 1)
    }

    @Test("media_type only accepts image or video")
    func rejectsInvalidMediaType() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        await #expect(throws: DatabaseError.self) {
            try await temporary.database.pool.write { db in
                try db.execute(sql: """
                    INSERT INTO images
                      (sha256, width, height, format, media_type, rating, is_favorite, added_at, view_count)
                    VALUES ('invalid-media', 1, 1, 'mp4', 'audio', 0, 0, '2026-01-01T00:00:00.000Z', 0)
                    """)
            }
        }
    }

    @Test("WAL and foreign keys are enabled")
    func usesWALAndForeignKeys() async throws {        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let journalMode = try await temporary.database.pool.read { db in
            try String.fetchOne(db, sql: "PRAGMA journal_mode")
        }
        #expect(journalMode?.lowercased() == "wal")

        let foreignKeys = try await temporary.database.pool.read { db in
            try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
        }
        #expect(foreignKeys == 1)
    }

    @Test("reopening an existing database keeps its data")
    func reopensExistingDatabase() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        _ = try await temporary.database.addFolder(path: temporary.directory.path)

        let reopened = try LibraryDatabase(url: temporary.directory.appending(path: "library.sqlite"))
        let folders = try await reopened.fetchFolders()
        try? reopened.pool.close()
        #expect(folders.count == 1)
        #expect(folders.first?.path == PathNormalizer.folderPath(temporary.directory))
    }

    @Test("rating outside 0...5 is rejected")
    func rejectsInvalidRating() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        await #expect(throws: DatabaseError.self) {
            try await temporary.database.pool.write { db in
                try db.execute(sql: """
                    INSERT INTO images
                      (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                    VALUES ('invalid-rating', 1, 1, 'png', 6, 0, '2026-01-01T00:00:00.000Z', 0)
                    """)
            }
        }
    }

    @Test("an image with files cannot be deleted")
    func restrictsImageDeletion() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "restrict")
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: temporary.directory.appending(path: "restrict.png").path
        )

        await #expect(throws: DatabaseError.self) {
            try await temporary.database.pool.write { db in
                try db.execute(sql: "DELETE FROM images WHERE id = ?", arguments: [imageID])
            }
        }
    }

    @Test("removing a folder keeps images and their files live")
    func removeFolderKeepsImages() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = temporary.directory.appending(path: "folder-a", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "folder-remove")
        let filePath = folderURL.appending(path: "image.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: filePath,
            folderID: folderID
        )

        try await temporary.database.removeFolder(id: folderID)

        let folders = try await temporary.database.fetchFolders()
        #expect(folders.isEmpty)

        let values = try await temporary.database.pool.read { db -> (Int64?, Int) in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT folder_id, is_missing FROM image_files WHERE path = ?",
                arguments: [filePath]
            ) else {
                return (nil, 0)
            }
            let storedFolderID: Int64? = row["folder_id"]
            let isMissing: Int = row["is_missing"]
            return (storedFolderID, isMissing)
        }
        #expect(values.0 == nil)
        #expect(values.1 == 0)

        let imageCount = try await temporary.database.pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM images WHERE id = ?", arguments: [imageID])
        }
        #expect(imageCount == 1)

        let all = try await temporary.database.fetchItems(filter: .all)
        #expect(all.map(\.sha256) == ["folder-remove"])
        #expect(all.first?.isMissing == false)
        #expect(all.first?.sourceFolderID == nil)
        #expect(try await temporary.database.fetchCount(filter: .missing) == 0)
    }
}

@Suite("Normalization")
struct NormalizationTests {
    @Test("ISO8601 strings sort chronologically")
    func iso8601SortsChronologically() {
        let early = ISO8601Timestamp.string(from: Date(timeIntervalSince1970: 0))
        let late = ISO8601Timestamp.string(from: Date(timeIntervalSince1970: 1_000_000))
        #expect(early < late)
        #expect(early.hasSuffix("Z"))
        #expect(late.hasSuffix("Z"))
    }

    @Test("NFC and NFD paths normalize to the same value")
    func normalizesUnicode() {
        let nfc = "が"
        let nfd = nfc.decomposedStringWithCanonicalMapping
        #expect(Array(nfc.utf8) != Array(nfd.utf8))
        #expect(PathNormalizer.path("/tmp/\(nfd)") == PathNormalizer.path("/tmp/\(nfc)"))
        #expect(PathNormalizer.tagName("  \(nfd)  ") == nfc)
    }
}

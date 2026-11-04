import Foundation
import GRDB

/// ライブラリDBの入口。WALの `DatabasePool` を保持し、読み書きをここに集約する。
final class LibraryDatabase: Sendable {
    let pool: DatabasePool

    init(url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.busyMode = .timeout(5)
        configuration.maximumReaderCount = 4
        configuration.prepareDatabase { db in
            // WALの書き込みを軽くする。耐久性はNAS上の画像ではなくDBにだけ関わる。
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }

        let pool = try DatabasePool(path: url.path, configuration: configuration)
        do {
            try Migrations.migrator.migrate(pool)
        } catch {
            try? pool.close()
            throw error
        }
        self.pool = pool
    }

    // MARK: - Folders

    func fetchFolders() async throws -> [FolderRecord] {
        try await pool.read { db in
            try FolderRecord.fetchAll(db, sql: "SELECT * FROM folders ORDER BY path")
        }
    }

    @discardableResult
    func addFolder(path: String, label: String? = nil) async throws -> FolderRecord {
        let normalized = PathNormalizer.folderPath(URL(fileURLWithPath: path, isDirectory: true))
        return try await pool.write { db in
            var folder = FolderRecord(
                id: nil,
                path: normalized,
                label: label,
                addedAt: ISO8601Timestamp.now(),
                lastScannedAt: nil,
                lastScanError: nil
            )
            try folder.insert(db)
            return folder
        }
    }

    /// 登録解除。画像と評価は残し、配下のファイル行をmissing扱いにする。
    func removeFolder(id: Int64) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE image_files SET folder_id = NULL, is_missing = 1 WHERE folder_id = ?",
                arguments: [id]
            )
            try db.execute(sql: "DELETE FROM folders WHERE id = ?", arguments: [id])
        }
    }

    // MARK: - Tags

    func fetchTags() async throws -> [TagRecord] {
        try await pool.read { db in
            try TagRecord.fetchAll(db, sql: "SELECT * FROM tags ORDER BY name")
        }
    }

    @discardableResult
    func addTag(name: String) async throws -> TagRecord {
        let normalized = PathNormalizer.tagName(name)
        return try await pool.write { db in
            var tag = TagRecord(id: nil, name: normalized)
            try tag.insert(db)
            return tag
        }
    }

    // MARK: - Scanning

    /// スキャン結果をまとめて登録する。M2-2では既存パスをスキップするだけ。
    /// 変更・移動・missingの判定はM2-3で追加する。
    @discardableResult
    func insertScannedFiles(
        _ files: [ScanFileInsert],
        addedAt: String = ISO8601Timestamp.now()
    ) async throws -> ScanInsertSummary {
        guard !files.isEmpty else { return ScanInsertSummary() }

        return try await pool.write { db in
            var summary = ScanInsertSummary()

            for file in files {
                let existingImageID = try Int64.fetchOne(
                    db,
                    sql: "SELECT image_id FROM image_files WHERE path = ?",
                    arguments: [file.path]
                )
                if existingImageID != nil {
                    summary.skippedExistingPaths += 1
                    continue
                }

                let knownImageID = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM images WHERE sha256 = ?",
                    arguments: [file.sha256]
                )

                let imageID: Int64
                if let knownImageID {
                    imageID = knownImageID
                    summary.duplicateContents += 1
                } else {
                    let imageArguments: StatementArguments = [
                        file.sha256, file.width, file.height, file.format, addedAt,
                    ]
                    try db.execute(sql: """
                        INSERT INTO images
                          (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                        VALUES (?, ?, ?, ?, 0, 0, ?, 0)
                        """, arguments: imageArguments)
                    imageID = db.lastInsertedRowID
                    summary.insertedImages += 1
                }

                let fileArguments: StatementArguments = [
                    imageID, file.path, file.folderID, file.fileName,
                    file.size, file.mtime, file.sortKey,
                ]
                try db.execute(sql: """
                    INSERT INTO image_files
                      (image_id, path, folder_id, file_name, size, mtime, is_missing, sort_key)
                    VALUES (?, ?, ?, ?, ?, ?, 0, ?)
                    """, arguments: fileArguments)
                summary.insertedFiles += 1
            }

            return summary
        }
    }

    // MARK: - Library items

    func fetchItems(filter: LibraryFilter) async throws -> [LibraryItem] {
        try await pool.read { db in
            let (filterClause, filterArguments) = Self.filterSQL(filter)
            var arguments: [Int64] = [Self.preferredFolderID(for: filter) ?? -1]
            arguments.append(contentsOf: filterArguments)

            let sql = """
            SELECT
              i.id AS image_id,
              i.sha256,
              i.width,
              i.height,
              i.format,
              i.rating,
              i.is_favorite,
              i.added_at,
              i.last_viewed_at,
              i.view_count,
              f.id AS file_id,
              f.path AS file_path,
              f.folder_id AS folder_id,
              f.is_missing AS is_missing
            FROM images i
            LEFT JOIN image_files f ON f.id = (
              SELECT f2.id
              FROM image_files f2
              WHERE f2.image_id = i.id
              ORDER BY
                CASE WHEN f2.folder_id = ? THEN 0 ELSE 1 END,
                f2.is_missing ASC,
                f2.id ASC
              LIMIT 1
            )
            WHERE \(filterClause)
            ORDER BY \(Self.orderSQL(filter))
            """

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            return rows.map(Self.makeItem)
        }
    }

    func fetchCount(filter: LibraryFilter) async throws -> Int {
        try await pool.read { db in
            let (filterClause, arguments) = Self.filterSQL(filter)
            return try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM images i WHERE \(filterClause)",
                arguments: StatementArguments(arguments)
            ) ?? 0
        }
    }

    // MARK: - Query construction

    private static func preferredFolderID(for filter: LibraryFilter) -> Int64? {
        if case .folder(let folderID) = filter {
            return folderID
        }
        return nil
    }

    private static func filterSQL(_ filter: LibraryFilter) -> (String, [Int64]) {
        switch filter {
        case .all, .recentlyAdded:
            return ("1", [])
        case .favorites:
            return ("i.is_favorite = 1", [])
        case .ratingAtLeast(let rating):
            return ("i.rating >= ?", [Int64(rating)])
        case .recentlyViewed:
            return ("i.last_viewed_at IS NOT NULL", [])
        case .missing:
            return (
                "NOT EXISTS (SELECT 1 FROM image_files m WHERE m.image_id = i.id AND m.is_missing = 0)",
                []
            )
        case .folder(let folderID):
            return (
                "EXISTS (SELECT 1 FROM image_files x WHERE x.image_id = i.id AND x.folder_id = ? AND x.is_missing = 0)",
                [folderID]
            )
        case .tag(let tagID):
            return (
                "EXISTS (SELECT 1 FROM image_tags it WHERE it.image_id = i.id AND it.tag_id = ?)",
                [tagID]
            )
        }
    }

    private static func orderSQL(_ filter: LibraryFilter) -> String {
        switch filter {
        case .recentlyAdded:
            return "i.added_at DESC, i.id DESC"
        case .recentlyViewed:
            return "i.last_viewed_at DESC, i.id DESC"
        default:
            return "COALESCE(f.sort_key, '') ASC, i.id ASC"
        }
    }

    private static func makeItem(_ row: Row) -> LibraryItem {
        let imageID: Int64 = row["image_id"]
        let sha256: String = row["sha256"]
        let width: Int = row["width"]
        let height: Int = row["height"]
        let format: String = row["format"]
        let rating: Int = row["rating"]
        let isFavoriteValue: Int = row["is_favorite"]
        let addedAt: String = row["added_at"]
        let lastViewedAt: String? = row["last_viewed_at"]
        let viewCount: Int = row["view_count"]
        let fileID: Int64? = row["file_id"]
        let filePath: String? = row["file_path"]
        let folderID: Int64? = row["folder_id"]
        let missingValue: Int? = row["is_missing"]

        return LibraryItem(
            imageID: imageID,
            sha256: sha256,
            width: width,
            height: height,
            format: format,
            rating: rating,
            isFavorite: isFavoriteValue != 0,
            addedAt: addedAt,
            lastViewedAt: lastViewedAt,
            viewCount: viewCount,
            sourceFileID: fileID,
            sourcePath: filePath,
            sourceFolderID: folderID,
            isMissing: missingValue.map { $0 != 0 } ?? true
        )
    }
}

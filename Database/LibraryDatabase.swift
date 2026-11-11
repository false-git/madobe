import Foundation
import GRDB

/// ライブラリDBの入口。WALの `DatabasePool` を保持し、読み書きをここに集約する。
final class LibraryDatabase: Sendable {
    let pool: DatabasePool

    init(url: URL, backupDirectory: URL? = nil) throws {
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
            // v1→v2の前にバックアップを取る。失敗したらマイグレーションしない。
            let backups = backupDirectory ?? url.deletingLastPathComponent()
                .appending(path: DatabaseBackup.directoryName, directoryHint: .isDirectory)
            try DatabaseBackup.createIfNeeded(
                pool: pool,
                migrator: Migrations.migrator,
                databaseURL: url,
                backupDirectory: backups
            )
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

    /// 登録解除。画像と評価は残し、フォルダとの紐付けだけを外す。
    /// `is_missing` は変更しない（実ファイルの不在は走査でだけ確定する）。
    func removeFolder(id: Int64) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE image_files SET folder_id = NULL WHERE folder_id = ?",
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

    func fetchTags(forImageID imageID: Int64) async throws -> [TagRecord] {
        try await pool.read { db in
            try TagRecord.fetchAll(
                db,
                sql: """
                    SELECT t.*
                    FROM tags t
                    JOIN image_tags it ON it.tag_id = t.id
                    WHERE it.image_id = ?
                    ORDER BY t.name
                    """,
                arguments: [imageID]
            )
        }
    }

    func attachTag(imageID: Int64, tagID: Int64) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO image_tags (image_id, tag_id) VALUES (?, ?)",
                arguments: [imageID, tagID]
            )
        }
    }

    func detachTag(imageID: Int64, tagID: Int64) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "DELETE FROM image_tags WHERE image_id = ? AND tag_id = ?",
                arguments: [imageID, tagID]
            )
        }
    }

    // MARK: - Ratings and history

    func setRating(imageID: Int64, rating: Int) async throws {
        let clamped = min(max(rating, 0), 5)
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE images SET rating = ? WHERE id = ?",
                arguments: [clamped, imageID]
            )
        }
    }

    func setFavorite(imageID: Int64, isFavorite: Bool) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE images SET is_favorite = ? WHERE id = ?",
                arguments: [isFavorite, imageID]
            )
        }
    }

    func markViewed(imageID: Int64, at timestamp: String = ISO8601Timestamp.now()) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE images SET last_viewed_at = ?, view_count = view_count + 1 WHERE id = ?",
                arguments: [timestamp, imageID]
            )
        }
    }

    // MARK: - Scanning

    /// 登録フォルダ内の既存ファイル行。差分判定の高速パスに使う。
    func fetchFiles(folderID: Int64) async throws -> [ExistingFileRecord] {
        try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, image_id, path, size, mtime, is_missing
                    FROM image_files
                    WHERE folder_id = ?
                    """,
                arguments: [folderID]
            )
            return rows.map { row in
                let fileID: Int64 = row["id"]
                let imageID: Int64 = row["image_id"]
                let path: String = row["path"]
                let size: Int64 = row["size"]
                let mtime: Double = row["mtime"]
                let isMissingValue: Int = row["is_missing"]
                return ExistingFileRecord(
                    fileID: fileID,
                    imageID: imageID,
                    path: path,
                    size: size,
                    mtime: mtime,
                    isMissing: isMissingValue != 0
                )
            }
        }
    }

    /// 指定ディレクトリ配下の既存ファイル行。サブディレクトリ走査用。
    func fetchFiles(folderID: Int64, underPath path: String) async throws -> [ExistingFileRecord] {
        let prefix = PathNormalizer.path(path)
        let lower = prefix + "/"
        let upper = prefix + "0"

        return try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, image_id, path, size, mtime, is_missing
                    FROM image_files
                    WHERE folder_id = ?
                      AND path >= ?
                      AND path < ?
                    """,
                arguments: [folderID, lower, upper]
            )
            return rows.map(Self.makeExistingFileRecord)
        }
    }

    /// パス一致の既存ファイル行。個別ファイル走査用。
    func fetchFiles(folderID: Int64, paths: [String]) async throws -> [ExistingFileRecord] {
        guard !paths.isEmpty else { return [] }
        let normalized = Array(Set(paths.map(PathNormalizer.path)))

        return try await pool.read { db in
            var result: [ExistingFileRecord] = []
            var index = 0
            while index < normalized.count {
                let end = min(index + 500, normalized.count)
                let chunk = Array(normalized[index..<end])
                let placeholders = Array(repeating: "?", count: chunk.count)
                    .joined(separator: ",")
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, image_id, path, size, mtime, is_missing
                        FROM image_files
                        WHERE folder_id = ?
                          AND path IN (\(placeholders))
                        """,
                    arguments: StatementArguments([folderID] + chunk)
                )
                result.append(contentsOf: rows.map(Self.makeExistingFileRecord))
                index = end
            }
            return result
        }
    }

    /// 1バッチ分の差分結果を適用する。
    private static func makeExistingFileRecord(_ row: Row) -> ExistingFileRecord {
        let fileID: Int64 = row["id"]
        let imageID: Int64 = row["image_id"]
        let path: String = row["path"]
        let size: Int64 = row["size"]
        let mtime: Double = row["mtime"]
        let isMissingValue: Int = row["is_missing"]
        return ExistingFileRecord(
            fileID: fileID,
            imageID: imageID,
            path: path,
            size: size,
            mtime: mtime,
            isMissing: isMissingValue != 0
        )
    }

    @discardableResult
    func applyScanBatch(
        _ actions: [ScanFileAction],
        addedAt: String = ISO8601Timestamp.now()
    ) async throws -> ScanApplySummary {
        guard !actions.isEmpty else { return ScanApplySummary() }

        return try await pool.write { db in
            var summary = ScanApplySummary()

            for action in actions {
                switch action {
                case .unchanged(let fileID, let folderID):
                    try db.execute(
                        sql: "UPDATE image_files SET folder_id = ?, is_missing = 0 WHERE id = ?",
                        arguments: [folderID, fileID]
                    )
                    summary.unchangedFiles += 1

                case .updated(let fileID, let file):
                    try Self.applyUpdate(
                        db,
                        fileID: fileID,
                        file: file,
                        addedAt: addedAt,
                        summary: &summary
                    )

                case .inserted(let file):
                    if let existingFileID = try Int64.fetchOne(
                        db,
                        sql: "SELECT id FROM image_files WHERE path = ?",
                        arguments: [file.path]
                    ) {
                        try Self.applyUpdate(
                            db,
                            fileID: existingFileID,
                            file: file,
                            addedAt: addedAt,
                            summary: &summary
                        )
                    } else {
                        try Self.insertNew(
                            db,
                            file: file,
                            addedAt: addedAt,
                            summary: &summary
                        )
                    }
                }
            }

            return summary
        }
    }

    /// 正常に列挙できたフォルダで見つからなかったファイルをmissingにする。
    /// 既にmissingの行は変更しない。
    func markFilesMissing(_ fileIDs: [Int64]) async throws -> Int {
        guard !fileIDs.isEmpty else { return 0 }

        return try await pool.write { db in
            var changed = 0
            var index = 0

            while index < fileIDs.count {
                let end = min(index + 500, fileIDs.count)
                let chunk = Array(fileIDs[index..<end])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                try db.execute(
                    sql: "UPDATE image_files SET is_missing = 1 WHERE id IN (\(placeholders)) AND is_missing = 0",
                    arguments: StatementArguments(chunk)
                )
                changed += db.changesCount
                index = end
            }

            return changed
        }
    }

    /// 明示的に削除されたパスをmissingにする。
    func markPathsMissing(_ paths: [String]) async throws -> Int {
        guard !paths.isEmpty else { return 0 }
        let normalized = Array(Set(paths.map(PathNormalizer.path)))

        return try await pool.write { db in
            var changed = 0
            var index = 0
            while index < normalized.count {
                let end = min(index + 500, normalized.count)
                let chunk = Array(normalized[index..<end])
                let placeholders = Array(repeating: "?", count: chunk.count)
                    .joined(separator: ",")
                try db.execute(
                    sql: """
                        UPDATE image_files
                        SET is_missing = 1
                        WHERE path IN (\(placeholders)) AND is_missing = 0
                        """,
                    arguments: StatementArguments(chunk)
                )
                changed += db.changesCount
                index = end
            }
            return changed
        }
    }

    /// 明示的に削除されたディレクトリ配下をmissingにする。
    func markUnderPathMissing(_ path: String) async throws -> Int {
        let prefix = PathNormalizer.path(path)
        let lower = prefix + "/"
        let upper = prefix + "0"

        return try await pool.write { db in
            try db.execute(
                sql: """
                    UPDATE image_files
                    SET is_missing = 1
                    WHERE path >= ? AND path < ? AND is_missing = 0
                    """,
                arguments: [lower, upper]
            )
            return db.changesCount
        }
    }

    /// 新規追加したファイル行と、同じ画像のmissing行を移動として統合する。
    /// 生きた行が新規行だけ、missing行がちょうど1件のときだけ行う。
    func coalesceMoves(newFileIDs: [Int64]) async throws -> Int {
        guard !newFileIDs.isEmpty else { return 0 }

        return try await pool.write { db in
            var moved = 0
            var processedImages = Set<Int64>()
            var index = 0

            while index < newFileIDs.count {
                let end = min(index + 500, newFileIDs.count)
                let chunk = Array(newFileIDs[index..<end])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let newRows = try Row.fetchAll(
                    db,
                    sql: "SELECT id, image_id FROM image_files WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(chunk)
                )

                for newRow in newRows {
                    let newFileID: Int64 = newRow["id"]
                    let imageID: Int64 = newRow["image_id"]
                    guard processedImages.insert(imageID).inserted else { continue }

                    let rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT id, path, folder_id, file_name, size, mtime, is_missing, sort_key
                            FROM image_files
                            WHERE image_id = ?
                            """,
                        arguments: [imageID]
                    )
                    let live = rows.filter { ($0["is_missing"] as Int) == 0 }
                    let missing = rows.filter { ($0["is_missing"] as Int) == 1 }

                    guard live.count == 1, missing.count == 1 else { continue }
                    guard let liveRow = live.first else { continue }
                    let liveFileID: Int64 = liveRow["id"]
                    guard liveFileID == newFileID else { continue }

                    let missingFileID: Int64 = missing[0]["id"]
                    let path: String = liveRow["path"]
                    let folderID: Int64? = liveRow["folder_id"]
                    let fileName: String = liveRow["file_name"]
                    let size: Int64 = liveRow["size"]
                    let mtime: Double = liveRow["mtime"]
                    let sortKey: String = liveRow["sort_key"]

                    let arguments: StatementArguments = [
                        path, folderID, fileName, size, mtime, sortKey, missingFileID,
                    ]
                    try db.execute(sql: "DELETE FROM image_files WHERE id = ?", arguments: [newFileID])
                    try db.execute(
                        sql: """
                            UPDATE image_files
                            SET path = ?, folder_id = ?, file_name = ?, size = ?, mtime = ?,
                                is_missing = 0, sort_key = ?
                            WHERE id = ?
                            """,
                        arguments: arguments
                    )
                    moved += 1
                }

                index = end
            }

            return moved
        }
    }

    func updateFolderScanStatus(
        folderID: Int64,
        lastScannedAt: String?,
        error: String?
    ) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE folders SET last_scanned_at = ?, last_scan_error = ? WHERE id = ?",
                arguments: [lastScannedAt, error, folderID]
            )
        }
    }

    private static func applyUpdate(
        _ db: Database,
        fileID: Int64,
        file: ScanFileInsert,
        addedAt: String,
        summary: inout ScanApplySummary
    ) throws {
        guard let currentRow = try Row.fetchOne(
            db,
            sql: "SELECT image_id, path FROM image_files WHERE id = ?",
            arguments: [fileID]
        ) else {
            return
        }
        let currentImageID: Int64 = currentRow["image_id"]
        let previousPath: String = currentRow["path"]

        let knownImageID = try Int64.fetchOne(
            db,
            sql: "SELECT id FROM images WHERE sha256 = ?",
            arguments: [file.sha256]
        )

        let imageID: Int64
        if let knownImageID {
            imageID = knownImageID
            if knownImageID != currentImageID {
                summary.relinkedFiles += 1
            }
            _ = try updateMetadataIfPending(db, imageID: imageID, file: file)
        } else {
            imageID = try insertImage(db, file: file, addedAt: addedAt)
            summary.insertedImages += 1
            summary.relinkedFiles += 1
        }

        if imageID != currentImageID {
            let remaining = try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*)
                    FROM image_files
                    WHERE image_id = ? AND id <> ?
                    """,
                arguments: [currentImageID, fileID]
            ) ?? 0
            if remaining == 0 {
                // 付け替えで旧画像が孤児になるときだけ、外れた行のパスを残す。
                try db.execute(
                    sql: "UPDATE images SET last_seen_path = ? WHERE id = ?",
                    arguments: [previousPath, currentImageID]
                )
            }
        }

        let arguments: StatementArguments = [
            imageID, file.path, file.folderID, file.fileName,
            file.size, file.mtime, file.sortKey, file.nameSortKey, fileID,
        ]
        try db.execute(
            sql: """
                UPDATE image_files
                SET image_id = ?, path = ?, folder_id = ?, file_name = ?,
                    size = ?, mtime = ?, is_missing = 0, sort_key = ?,
                    name_sort_key = ?
                WHERE id = ?
                """,
            arguments: arguments
        )

        // ファイル行を受け取った画像は孤児ではない。
        try db.execute(
            sql: "UPDATE images SET last_seen_path = NULL WHERE id = ?",
            arguments: [imageID]
        )
        summary.updatedFiles += 1
    }

    private static func insertNew(
        _ db: Database,
        file: ScanFileInsert,
        addedAt: String,
        summary: inout ScanApplySummary
    ) throws {
        let knownImageID = try Int64.fetchOne(
            db,
            sql: "SELECT id FROM images WHERE sha256 = ?",
            arguments: [file.sha256]
        )

        let imageID: Int64
        if let knownImageID {
            imageID = knownImageID
            summary.duplicateContents += 1
            _ = try updateMetadataIfPending(db, imageID: imageID, file: file)
        } else {
            imageID = try insertImage(db, file: file, addedAt: addedAt)
            summary.insertedImages += 1
        }

        let arguments: StatementArguments = [
            imageID, file.path, file.folderID, file.fileName,
            file.size, file.mtime, file.sortKey, file.nameSortKey,
        ]
        try db.execute(
            sql: """
                INSERT INTO image_files
                  (image_id, path, folder_id, file_name, size, mtime,
                   is_missing, sort_key, name_sort_key)
                VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?)
                """,
            arguments: arguments
        )

        // 孤児だった画像にファイル行が戻ったら、最終確認パスは不要になる。
        try db.execute(
            sql: "UPDATE images SET last_seen_path = NULL WHERE id = ?",
            arguments: [imageID]
        )
        summary.insertedFiles += 1
        summary.insertedFileIDs.append(db.lastInsertedRowID)
    }

    private static func insertImage(
        _ db: Database,
        file: ScanFileInsert,
        addedAt: String
    ) throws -> Int64 {
        let metadata = file.metadata
        let lorasJSON = file.metadataState == .parsed
            ? LoraCoding.encode(metadata?.loras ?? [])
            : nil
        let arguments: StatementArguments = [
            file.sha256, file.width, file.height, file.format,
            file.mediaType.rawValue, file.durationMS, addedAt,
            metadata?.prompt,
            metadata?.negativePrompt,
            metadata?.seed,
            metadata?.model,
            metadata?.sampler,
            metadata?.steps,
            metadata?.cfgScale,
            lorasJSON,
            metadata?.rawParameters,
            file.metadataState.rawValue,
            file.metadataParserVersion,
        ]
        try db.execute(
            sql: """
                INSERT INTO images
                  (sha256, width, height, format, media_type, duration_ms,
                   rating, is_favorite, added_at, view_count,
                   prompt, negative_prompt, seed, model, sampler, steps, cfg_scale,
                   loras, raw_parameters, metadata_state, metadata_parser_version)
                VALUES (?, ?, ?, ?, ?, ?, 0, 0, ?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: arguments
        )
        return db.lastInsertedRowID
    }

    /// 既存画像が未処理のときだけ、走査で得たメタデータを補う。
    private static func updateMetadataIfPending(
        _ db: Database,
        imageID: Int64,
        file: ScanFileInsert
    ) throws -> Bool {
        guard file.metadataState != .pending else { return false }
        guard let state = try Int.fetchOne(
            db,
            sql: "SELECT metadata_state FROM images WHERE id = ?",
            arguments: [imageID]
        ), state == MetadataState.pending.rawValue else {
            return false
        }

        let metadata = file.metadata
        let lorasJSON = file.metadataState == .parsed
            ? LoraCoding.encode(metadata?.loras ?? [])
            : nil
        try db.execute(
            sql: """
                UPDATE images
                SET prompt = ?, negative_prompt = ?, seed = ?, model = ?,
                    sampler = ?, steps = ?, cfg_scale = ?, loras = ?,
                    raw_parameters = ?, metadata_state = ?, metadata_parser_version = ?
                WHERE id = ?
                """,
            arguments: [
                metadata?.prompt,
                metadata?.negativePrompt,
                metadata?.seed,
                metadata?.model,
                metadata?.sampler,
                metadata?.steps,
                metadata?.cfgScale,
                lorasJSON,
                metadata?.rawParameters,
                file.metadataState.rawValue,
                MetadataParserVersion.current,
                imageID,
            ]
        )
        return true
    }

    // MARK: - Library items

    func fetchItems(
        query: LibraryQuery,
        sort: LibrarySortOrder = .fileName,
        referenceDate: Date = Date()
    ) async throws -> [LibraryItem] {
        let parts = Self.queryParts(query, referenceDate: referenceDate)
        var values: [(any DatabaseValueConvertible)?] = [
            Self.preferredFolderID(for: query.filter) ?? -1,
        ]
        values.append(contentsOf: parts.arguments)
        let fromSQL = parts.fromSQL
        let whereSQL = parts.whereSQL
        let orderSQL = Self.orderSQL(filter: query.filter, sort: sort)
        let limitSQL = Self.limitSQL(for: query.filter)
        let arguments = QueryArguments(values: values)

        return try await pool.read { db in
            let sql = """
            SELECT
              i.id AS image_id,
              i.sha256,
              i.width,
              i.height,
              i.format,
              i.media_type,
              i.duration_ms,
              i.rating,
              i.is_favorite,
              i.added_at,
              i.last_viewed_at,
              i.view_count,
              i.last_seen_path,
              f.id AS file_id,
              f.path AS file_path,
              f.file_name AS file_name,
              f.folder_id AS folder_id,
              f.size AS file_size,
              f.mtime AS file_mtime,
              f.is_missing AS is_missing,
              (SELECT COUNT(*)
               FROM image_files lc
               WHERE lc.image_id = i.id AND lc.is_missing = 0) AS live_file_count
            FROM \(fromSQL)
            LEFT JOIN image_files f ON f.id = (
              SELECT f2.id
              FROM image_files f2
              WHERE f2.image_id = i.id
              ORDER BY
                f2.is_missing ASC,
                CASE WHEN f2.folder_id = ? THEN 0 ELSE 1 END,
                CASE WHEN f2.folder_id IS NULL THEN 1 ELSE 0 END,
                f2.folder_id ASC,
                f2.id ASC
              LIMIT 1
            )
            WHERE \(whereSQL)
            ORDER BY \(orderSQL)
            \(limitSQL)
            """

            let rows = try Row.fetchAll(
                db,
                sql: sql,
                arguments: StatementArguments(arguments.values)
            )
            return rows.map(Self.makeItem)
        }
    }

    /// 既存の呼び出しとの互換用。検索条件なしのクエリとして扱う。
    func fetchItems(
        filter: LibraryFilter,
        sort: LibrarySortOrder = .fileName,
        referenceDate: Date = Date()
    ) async throws -> [LibraryItem] {
        try await fetchItems(
            query: LibraryQuery(filter: filter),
            sort: sort,
            referenceDate: referenceDate
        )
    }

    func fetchCount(
        query: LibraryQuery,
        referenceDate: Date = Date()
    ) async throws -> Int {
        let parts = Self.queryParts(query, referenceDate: referenceDate)
        let fromSQL = parts.fromSQL
        let whereSQL = parts.whereSQL
        let arguments = QueryArguments(values: parts.arguments)
        let limitSQL = Self.limitSQL(for: query.filter)

        return try await pool.read { db in
            let sql: String
            if limitSQL.isEmpty {
                sql = "SELECT COUNT(*) FROM \(fromSQL) WHERE \(whereSQL)"
            } else {
                let orderSQL = Self.orderSQL(filter: query.filter, sort: .fileName)
                sql = """
                    SELECT COUNT(*)
                    FROM (
                      SELECT i.id
                      FROM \(fromSQL)
                      WHERE \(whereSQL)
                      ORDER BY \(orderSQL)
                      \(limitSQL)
                    )
                    """
            }
            return try Int.fetchOne(
                db,
                sql: sql,
                arguments: StatementArguments(arguments.values)
            ) ?? 0
        }
    }

    /// 既存の呼び出しとの互換用。検索条件なしのクエリとして扱う。
    func fetchCount(
        filter: LibraryFilter,
        referenceDate: Date = Date()
    ) async throws -> Int {
        try await fetchCount(
            query: LibraryQuery(filter: filter),
            referenceDate: referenceDate
        )
    }

    func fetchModels() async throws -> [String] {
        try await pool.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT model
                    FROM images
                    WHERE model IS NOT NULL AND model <> ''
                    ORDER BY model COLLATE NOCASE
                    LIMIT 500
                    """
            )
        }
    }

    // MARK: - Query construction

    private static func preferredFolderID(for filter: LibraryFilter) -> Int64? {
        if case .folder(let folderID) = filter {
            return folderID
        }
        return nil
    }

    /// FROM句、WHERE句、引数を返す。コレクションだけ `collection_items` とJOINする。
    private static func filterSQL(_ filter: LibraryFilter) -> (String, String, [Int64]) {
        switch filter {
        case .all, .recentlyAdded:
            return ("images i", "1", [])
        case .favorites:
            return ("images i", "i.is_favorite = 1", [])
        case .ratingAtLeast(let rating):
            return ("images i", "i.rating >= ?", [Int64(rating)])
        case .recentlyViewed:
            return ("images i", "i.last_viewed_at IS NOT NULL", [])
        case .missing:
            return (
                "images i",
                "NOT EXISTS (SELECT 1 FROM image_files m WHERE m.image_id = i.id AND m.is_missing = 0)",
                []
            )
        case .folder(let folderID):
            return (
                "images i",
                "EXISTS (SELECT 1 FROM image_files x WHERE x.image_id = i.id AND x.folder_id = ? AND x.is_missing = 0)",
                [folderID]
            )
        case .tag(let tagID):
            return (
                "images i",
                "EXISTS (SELECT 1 FROM image_tags it WHERE it.image_id = i.id AND it.tag_id = ?)",
                [tagID]
            )
        case .collection(let collectionID):
            return (
                "collection_items ci JOIN images i ON i.id = ci.image_id",
                "ci.collection_id = ?",
                [collectionID]
            )
        }
    }

    private struct QueryParts {
        let fromSQL: String
        let whereSQL: String
        let arguments: [(any DatabaseValueConvertible)?]
    }

    /// GRDBの引数配列はexistentialを含むため、読み取りクロージャへ渡す用に包む。
    private struct QueryArguments: @unchecked Sendable {
        let values: [(any DatabaseValueConvertible)?]
    }

    private static func queryParts(
        _ query: LibraryQuery,
        referenceDate: Date
    ) -> QueryParts {
        let (baseFrom, filterClause, filterArguments) = filterSQL(query.filter)
        var fromSQL = baseFrom
        var clauses = [filterClause]
        var arguments: [(any DatabaseValueConvertible)?] = filterArguments.map {
            $0 as (any DatabaseValueConvertible)?
        }

        switch query.filter {
        case .recentlyAdded:
            clauses[0] = "i.added_at >= ?"
            arguments.append(recentCutoff(referenceDate))
        case .recentlyViewed:
            clauses[0] = "i.last_viewed_at IS NOT NULL AND i.last_viewed_at >= ?"
            arguments.append(recentCutoff(referenceDate))
        default:
            break
        }

        if let ftsQuery = FTSQueryBuilder.make(query.normalizedSearchText) {
            fromSQL += " JOIN images_fts ON images_fts.rowid = i.id"
            clauses.append("images_fts MATCH ?")
            arguments.append(ftsQuery)
        }

        if let model = query.normalizedModel {
            clauses.append("i.model = ?")
            arguments.append(model)
        }

        if let seed = query.seed {
            clauses.append("i.seed = ?")
            arguments.append(seed)
        }

        if let rating = query.effectiveMinimumRating {
            clauses.append("i.rating >= ?")
            arguments.append(rating)
        }

        if let lora = query.normalizedLoraName {
            clauses.append("""
                i.loras IS NOT NULL
                AND json_valid(i.loras)
                AND EXISTS (
                  SELECT 1
                  FROM json_each(i.loras) j
                  WHERE instr(lower(json_extract(j.value, '$.name')), lower(?)) > 0
                )
                """)
            arguments.append(lora)
        }

        return QueryParts(
            fromSQL: fromSQL,
            whereSQL: clauses.joined(separator: " AND "),
            arguments: arguments
        )
    }

    private static func recentCutoff(_ referenceDate: Date) -> String {
        ISO8601Timestamp.string(
            from: referenceDate.addingTimeInterval(-RecentFilterLimits.window)
        )
    }

    private static func limitSQL(for filter: LibraryFilter) -> String {
        switch filter {
        case .recentlyAdded, .recentlyViewed:
            return "LIMIT \(RecentFilterLimits.limit)"
        default:
            return ""
        }
    }

    private static func orderSQL(filter: LibraryFilter, sort: LibrarySortOrder) -> String {
        switch filter {
        case .recentlyAdded:
            return "i.added_at DESC, i.id DESC"
        case .recentlyViewed:
            return "i.last_viewed_at DESC, i.id DESC"
        default:
            break
        }

        if case .collection = filter, sort == .manual {
            return "ci.position ASC"
        }

        switch sort {
        case .manual, .fileName:
            return "COALESCE(f.name_sort_key, '') ASC, i.id ASC"
        case .addedAt:
            return "i.added_at DESC, i.id DESC"
        case .addedAtAscending:
            return "i.added_at ASC, i.id ASC"
        case .fileDate:
            return "COALESCE(f.mtime, 0) DESC, COALESCE(f.name_sort_key, '') ASC, i.id ASC"
        case .fileDateAscending:
            return "COALESCE(f.mtime, 0) ASC, COALESCE(f.name_sort_key, '') ASC, i.id ASC"
        case .rating:
            return "i.rating DESC, COALESCE(f.name_sort_key, '') ASC, i.id ASC"
        case .random:
            // 実際の並べ替えはLibraryStoreの固定シャッフルで行う。
            return "COALESCE(f.name_sort_key, '') ASC, i.id ASC"
        }
    }

    private static func makeItem(_ row: Row) -> LibraryItem {
        let imageID: Int64 = row["image_id"]
        let sha256: String = row["sha256"]
        let width: Int = row["width"]
        let height: Int = row["height"]
        let format: String = row["format"]
        let mediaTypeValue: String = row["media_type"]
        let durationMS: Int64? = row["duration_ms"]
        let rating: Int = row["rating"]
        let isFavoriteValue: Int = row["is_favorite"]
        let addedAt: String = row["added_at"]
        let lastViewedAt: String? = row["last_viewed_at"]
        let viewCount: Int = row["view_count"]
        let lastSeenPath: String? = row["last_seen_path"]
        let fileID: Int64? = row["file_id"]
        let filePath: String? = row["file_path"]
        let fileName: String? = row["file_name"]
        let folderID: Int64? = row["folder_id"]
        let fileSize: Int64? = row["file_size"]
        let fileMTime: Double? = row["file_mtime"]
        let missingValue: Int? = row["is_missing"]
        let liveFileCount: Int = row["live_file_count"]

        return LibraryItem(
            imageID: imageID,
            sha256: sha256,
            width: width,
            height: height,
            format: format,
            mediaType: MediaType(rawValue: mediaTypeValue) ?? .image,
            durationMS: durationMS,
            rating: rating,
            isFavorite: isFavoriteValue != 0,
            addedAt: addedAt,
            lastViewedAt: lastViewedAt,
            viewCount: viewCount,
            sourceFileID: fileID,
            sourcePath: filePath,
            sourceFileName: fileName,
            sourceFolderID: folderID,
            sourceSize: fileSize,
            sourceMTime: fileMTime,
            isMissing: missingValue.map { $0 != 0 } ?? true,
            liveFileCount: liveFileCount,
            lastSeenPath: lastSeenPath
        )
    }
}

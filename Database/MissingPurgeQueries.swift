import Foundation
import GRDB

struct MissingPurgeCandidateFile: Sendable, Equatable {
    let path: String
    let folderID: Int64?
}

struct MissingPurgeCandidate: Sendable, Equatable {
    let imageID: Int64
    let sha256: String
    let files: [MissingPurgeCandidateFile]
}

struct MissingPurgeTarget: Sendable, Equatable, Hashable {
    let imageID: Int64
    let sha256: String
}

struct MissingPurgeResult: Sendable, Equatable {
    var deletedImages = 0
    var deletedFiles = 0
    var affectedCollectionIDs: [Int64] = []
    var sha256Values: [String] = []
}

extension LibraryDatabase {
    /// 全ファイル行が missing の画像と、そのパスを返す。ファイル行0件の画像も含む。
    func fetchMissingPurgeCandidates() async throws -> [MissingPurgeCandidate] {
        try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT i.id AS image_id, i.sha256, f.path, f.folder_id
                    FROM images i
                    LEFT JOIN image_files f ON f.image_id = i.id
                    WHERE NOT EXISTS (
                      SELECT 1 FROM image_files live
                      WHERE live.image_id = i.id AND live.is_missing = 0
                    )
                    ORDER BY i.id, f.id
                    """
            )

            var result: [MissingPurgeCandidate] = []
            var currentID: Int64?
            var currentSHA = ""
            var files: [MissingPurgeCandidateFile] = []

            func flush() {
                guard let currentID else { return }
                result.append(MissingPurgeCandidate(
                    imageID: currentID,
                    sha256: currentSHA,
                    files: files
                ))
                files = []
            }

            for row in rows {
                let imageID: Int64 = row["image_id"]
                if currentID != imageID {
                    flush()
                    currentID = imageID
                    currentSHA = row["sha256"]
                }

                let path: String? = row["path"]
                if let path {
                    let folderID: Int64? = row["folder_id"]
                    files.append(MissingPurgeCandidateFile(
                        path: path,
                        folderID: folderID
                    ))
                }
            }
            flush()

            return result
        }
    }

    /// 実在が確認できたパスを missing から戻す。
    func markPathsPresent(_ paths: [String]) async throws -> Int {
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
                        SET is_missing = 0
                        WHERE path IN (\(placeholders)) AND is_missing = 1
                        """,
                    arguments: StatementArguments(chunk)
                )
                changed += db.changesCount
                index = end
            }
            return changed
        }
    }

    /// 実体なし画像を1トランザクションで削除する。
    /// コレクションの position は削除後に詰める。
    func purgeMissingImages(
        _ targets: [MissingPurgeTarget]
    ) async throws -> MissingPurgeResult {
        guard !targets.isEmpty else { return MissingPurgeResult() }

        return try await pool.write { db in
            try db.execute(sql: """
                CREATE TEMP TABLE IF NOT EXISTS purge_targets (
                  image_id INTEGER PRIMARY KEY
                )
                """)
            try db.execute(sql: "DELETE FROM purge_targets")

            var index = 0
            while index < targets.count {
                let end = min(index + 500, targets.count)
                let chunk = targets[index..<end].map(\.imageID)
                let placeholders = Array(repeating: "(?)", count: chunk.count)
                    .joined(separator: ",")
                try db.execute(
                    sql: "INSERT OR IGNORE INTO purge_targets (image_id) VALUES \(placeholders)",
                    arguments: StatementArguments(chunk)
                )
                index = end
            }

            // 再確認後に実体が現れた画像は対象から外す。
            try db.execute(sql: """
                DELETE FROM purge_targets
                WHERE EXISTS (
                  SELECT 1 FROM image_files f
                  WHERE f.image_id = purge_targets.image_id AND f.is_missing = 0
                )
                """)

            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT i.id, i.sha256
                    FROM images i
                    JOIN purge_targets p ON p.image_id = i.id
                    ORDER BY i.id
                    """
            )
            let sha256Values: [String] = rows.map { $0["sha256"] }
            let imageIDs = rows.map { row -> Int64 in row["id"] }

            let affectedCollectionIDs = try Int64.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT collection_id
                    FROM collection_items
                    WHERE image_id IN (SELECT image_id FROM purge_targets)
                    ORDER BY collection_id
                    """
            )

            let deletedFiles = try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*)
                    FROM image_files
                    WHERE image_id IN (SELECT image_id FROM purge_targets)
                    """
            ) ?? 0

            try db.execute(sql: """
                DELETE FROM collection_items
                WHERE image_id IN (SELECT image_id FROM purge_targets)
                """)

            try Self.compactCollectionPositions(affectedCollectionIDs, in: db)

            try db.execute(sql: """
                DELETE FROM image_files
                WHERE image_id IN (SELECT image_id FROM purge_targets)
                """)

            if imageIDs.isEmpty {
                return MissingPurgeResult()
            }

            var deletedImages = 0
            var deleteIndex = 0
            while deleteIndex < imageIDs.count {
                let end = min(deleteIndex + 500, imageIDs.count)
                let chunk = Array(imageIDs[deleteIndex..<end])
                let placeholders = Array(repeating: "?", count: chunk.count)
                    .joined(separator: ",")
                try db.execute(
                    sql: "DELETE FROM images WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(chunk)
                )
                deletedImages += db.changesCount
                deleteIndex = end
            }

            return MissingPurgeResult(
                deletedImages: deletedImages,
                deletedFiles: deletedFiles,
                affectedCollectionIDs: affectedCollectionIDs,
                sha256Values: sha256Values
            )
        }
    }
}

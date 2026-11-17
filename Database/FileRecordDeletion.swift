import Foundation
import GRDB

struct MissingFileDeletionResult: Sendable, Equatable {
    var deleted = false
    var remainingFileCount = 0
    var lastSeenPath: String?
}

extension LibraryDatabase {
    /// missing のファイル行を1件だけ削除する。
    /// 画像の最後の1行を削除する場合は、削除前に `images.last_seen_path` へパスを記録する。
    /// 実在行（`is_missing = 0`）は対象にしない。
    func deleteMissingFileRecord(
        imageID: Int64,
        path: String
    ) async throws -> MissingFileDeletionResult {
        let normalizedPath = PathNormalizer.path(path)

        return try await pool.write { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT id, image_id, is_missing
                    FROM image_files
                    WHERE path = ?
                    """,
                arguments: [normalizedPath]
            ) else {
                return MissingFileDeletionResult()
            }

            let fileID: Int64 = row["id"]
            let rowImageID: Int64 = row["image_id"]
            let isMissingValue: Int = row["is_missing"]

            guard rowImageID == imageID, isMissingValue != 0 else {
                return MissingFileDeletionResult()
            }

            let fileCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM image_files WHERE image_id = ?",
                arguments: [imageID]
            ) ?? 0

            let isLastFile = fileCount <= 1
            if isLastFile {
                try db.execute(
                    sql: "UPDATE images SET last_seen_path = ? WHERE id = ?",
                    arguments: [normalizedPath, imageID]
                )
            }

            try db.execute(
                sql: "DELETE FROM image_files WHERE id = ?",
                arguments: [fileID]
            )

            return MissingFileDeletionResult(
                deleted: true,
                remainingFileCount: max(fileCount - 1, 0),
                lastSeenPath: isLastFile ? normalizedPath : nil
            )
        }
    }
}

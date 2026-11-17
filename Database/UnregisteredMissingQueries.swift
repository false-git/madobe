import Foundation
import GRDB

extension LibraryDatabase {
    /// `folder_id` が NULL のまま実在扱いになっているファイル行をID順に返す。
    /// 登録解除や登録外フォルダの削除で残った古い行を対象にする。
    func fetchUnregisteredLiveCandidates(
        afterFileID: Int64,
        limit: Int
    ) async throws -> [MissingRepairCandidate] {
        guard limit > 0 else { return [] }

        return try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, path
                    FROM image_files
                    WHERE folder_id IS NULL
                      AND is_missing = 0
                      AND id > ?
                    ORDER BY id
                    LIMIT ?
                    """,
                arguments: [afterFileID, limit]
            )
            return rows.map { row in
                let fileID: Int64 = row["id"]
                let path: String = row["path"]
                return MissingRepairCandidate(fileID: fileID, path: path)
            }
        }
    }

    /// 実体の不在を確認できた未登録行だけを missing にする。
    /// 途中でフォルダに再登録されていた場合は変更しない。
    func markUnregisteredFilesMissing(_ fileIDs: [Int64]) async throws -> Int {
        guard !fileIDs.isEmpty else { return 0 }

        return try await pool.write { db in
            var changed = 0
            var index = 0

            while index < fileIDs.count {
                let end = min(index + 500, fileIDs.count)
                let chunk = Array(fileIDs[index..<end])
                let placeholders = Array(repeating: "?", count: chunk.count)
                    .joined(separator: ",")
                try db.execute(
                    sql: """
                        UPDATE image_files
                        SET is_missing = 1
                        WHERE id IN (\(placeholders))
                          AND folder_id IS NULL
                          AND is_missing = 0
                        """,
                    arguments: StatementArguments(chunk)
                )
                changed += db.changesCount
                index = end
            }

            return changed
        }
    }
}

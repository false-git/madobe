import Foundation
import GRDB

/// 登録解除で missing になった旧データを修復するための候補。
struct MissingRepairCandidate: Sendable, Equatable {
    let fileID: Int64
    let path: String
}

extension LibraryDatabase {
    /// `folder_id` が NULL かつ missing のファイル行をID順に返す。
    func fetchMissingRepairCandidates(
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
                      AND is_missing = 1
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

    /// 実在が確認できた旧missing行だけを0に戻す。
    /// 途中でフォルダに再登録されていた場合は変更しない。
    func markMissingRepairFilesPresent(_ fileIDs: [Int64]) async throws -> Int {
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
                        SET is_missing = 0
                        WHERE id IN (\(placeholders))
                          AND folder_id IS NULL
                          AND is_missing = 1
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

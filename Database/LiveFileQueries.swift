import Foundation
import GRDB

extension LibraryDatabase {
    /// 実在するファイル行のパスを画像IDごとに返す。
    /// 代表ファイルと同じ優先順（登録順・行ID順）で並べる。
    func fetchLiveFilePaths(imageIDs: [Int64]) async throws -> [Int64: [String]] {
        let uniqueIDs = Array(Set(imageIDs))
        guard !uniqueIDs.isEmpty else { return [:] }

        return try await pool.read { db in
            var result: [Int64: [String]] = [:]
            var index = 0

            while index < uniqueIDs.count {
                let end = min(index + 500, uniqueIDs.count)
                let chunk = Array(uniqueIDs[index..<end])
                let placeholders = Array(repeating: "?", count: chunk.count)
                    .joined(separator: ",")
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT image_id, path
                        FROM image_files
                        WHERE image_id IN (\(placeholders))
                          AND is_missing = 0
                        ORDER BY
                          image_id ASC,
                          CASE WHEN folder_id IS NULL THEN 1 ELSE 0 END ASC,
                          folder_id ASC,
                          id ASC
                        """,
                    arguments: StatementArguments(chunk)
                )

                for row in rows {
                    let imageID: Int64 = row["image_id"]
                    let path: String = row["path"]
                    result[imageID, default: []].append(path)
                }

                index = end
            }

            return result
        }
    }
}

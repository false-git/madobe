import Foundation
import GRDB

struct CollectionAddResult: Sendable, Equatable {
    var added: Int
    var skipped: Int
}

enum CollectionError: Error, LocalizedError, Sendable {
    case emptyName

    var errorDescription: String? {
        switch self {
        case .emptyName:
            return "コレクション名を入力してください。"
        }
    }
}

/// M3のコレクション操作。UIからは LibraryService 経由で呼ぶ。
extension LibraryDatabase {
    // MARK: - Collections

    func fetchCollections() async throws -> [CollectionRecord] {
        try await pool.read { db in
            try CollectionRecord.fetchAll(
                db,
                sql: "SELECT * FROM collections ORDER BY name COLLATE NOCASE ASC, id ASC"
            )
        }
    }

    @discardableResult
    func createCollection(name: String) async throws -> CollectionRecord {
        let normalized = PathNormalizer.collectionName(name)
        guard !normalized.isEmpty else { throw CollectionError.emptyName }
        return try await pool.write { db in
            var collection = CollectionRecord(
                id: nil,
                name: normalized,
                createdAt: ISO8601Timestamp.now()
            )
            try collection.insert(db)
            return collection
        }
    }

    func renameCollection(id: Int64, name: String) async throws {
        let normalized = PathNormalizer.collectionName(name)
        guard !normalized.isEmpty else { throw CollectionError.emptyName }
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE collections SET name = ? WHERE id = ?",
                arguments: [normalized, id]
            )
        }
    }

    func deleteCollection(id: Int64) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM collections WHERE id = ?", arguments: [id])
        }
    }

    func fetchCollectionCounts() async throws -> [Int64: Int] {
        try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT collection_id, COUNT(*) AS item_count FROM collection_items GROUP BY collection_id"
            )
            var result: [Int64: Int] = [:]
            for row in rows {
                let collectionID: Int64 = row["collection_id"]
                let count: Int = row["item_count"]
                result[collectionID] = count
            }
            return result
        }
    }

    func fetchCollectionImageIDs(collectionID: Int64) async throws -> Set<Int64> {
        try await pool.read { db in
            Set(try Int64.fetchAll(
                db,
                sql: "SELECT image_id FROM collection_items WHERE collection_id = ?",
                arguments: [collectionID]
            ))
        }
    }

    // MARK: - Items

    /// 表示順で末尾に追加する。既に含まれる画像はスキップする。
    @discardableResult
    func addImages(
        _ imageIDs: [Int64],
        toCollection collectionID: Int64,
        addedAt: String = ISO8601Timestamp.now()
    ) async throws -> CollectionAddResult {
        guard !imageIDs.isEmpty else { return CollectionAddResult(added: 0, skipped: 0) }

        return try await pool.write { db in
            let existing = Set(try Int64.fetchAll(
                db,
                sql: "SELECT image_id FROM collection_items WHERE collection_id = ?",
                arguments: [collectionID]
            ))
            var nextPosition = (try Int64.fetchOne(
                db,
                sql: "SELECT COALESCE(MAX(position), -1) FROM collection_items WHERE collection_id = ?",
                arguments: [collectionID]
            ) ?? -1) + 1

            var seen = Set<Int64>()
            var added = 0
            var skipped = 0
            for imageID in imageIDs {
                guard !existing.contains(imageID), seen.insert(imageID).inserted else {
                    skipped += 1
                    continue
                }
                try db.execute(
                    sql: """
                        INSERT INTO collection_items
                          (collection_id, image_id, position, added_at)
                        VALUES (?, ?, ?, ?)
                        """,
                    arguments: [collectionID, imageID, nextPosition, addedAt]
                )
                nextPosition += 1
                added += 1
            }

            return CollectionAddResult(added: added, skipped: skipped)
        }
    }

    /// 選択した画像を1ブロックとして `toIndex` の直前へ移動する。
    /// 返り値は移動後の画像ID順。
    @discardableResult
    func moveImages(
        inCollection collectionID: Int64,
        moving imageIDs: [Int64],
        toIndex requestedIndex: Int
    ) async throws -> [Int64] {
        let movingSet = Set(imageIDs)
        guard !movingSet.isEmpty else { return [] }

        return try await pool.write { db in
            let current = try Int64.fetchAll(
                db,
                sql: "SELECT image_id FROM collection_items WHERE collection_id = ? ORDER BY position ASC",
                arguments: [collectionID]
            )
            guard !current.isEmpty, movingSet.isSubset(of: Set(current)) else {
                return current
            }

            let movingOrdered = current.filter { movingSet.contains($0) }
            var remaining = current.filter { !movingSet.contains($0) }
            let target = min(max(requestedIndex, 0), remaining.count)
            remaining.insert(contentsOf: movingOrdered, at: target)

            guard remaining != current else { return current }

            try Self.rewriteOrder(
                db,
                collectionID: collectionID,
                current: current,
                ordered: remaining
            )
            return remaining
        }
    }

    /// コレクションから画像を外す。画像・評価は残る。返り値は削除件数。
    @discardableResult
    func removeImages(
        _ imageIDs: [Int64],
        fromCollection collectionID: Int64
    ) async throws -> Int {
        let removing = Set(imageIDs)
        guard !removing.isEmpty else { return 0 }

        return try await pool.write { db in
            let current = try Int64.fetchAll(
                db,
                sql: "SELECT image_id FROM collection_items WHERE collection_id = ? ORDER BY position ASC",
                arguments: [collectionID]
            )
            let remaining = current.filter { !removing.contains($0) }
            let removed = current.count - remaining.count
            guard removed > 0 else { return 0 }

            let placeholders = Array(repeating: "?", count: removing.count).joined(separator: ",")
            try db.execute(
                sql: """
                    DELETE FROM collection_items
                    WHERE collection_id = ? AND image_id IN (\(placeholders))
                    """,
                arguments: StatementArguments([collectionID] + Array(removing))
            )

            if !remaining.isEmpty {
                try Self.rewriteAll(
                    db,
                    collectionID: collectionID,
                    currentCount: current.count,
                    ordered: remaining
                )
            }

            return removed
        }
    }

    // MARK: - Ordering

    /// パージ後の position を0始まりの連番に詰める。
    /// 一時的に全行を後ろへ逃がしてから、元の順序で振り直す。
    static func compactCollectionPositions(
        _ collectionIDs: [Int64],
        in db: Database
    ) throws {
        for collectionID in collectionIDs {
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT image_id, position
                    FROM collection_items
                    WHERE collection_id = ?
                    ORDER BY position ASC
                    """,
                arguments: [collectionID]
            )
            guard !rows.isEmpty else { continue }

            let maxPosition = rows.reduce(Int64(0)) { partial, row in
                let position: Int64 = row["position"]
                return max(partial, position)
            }
            try db.execute(
                sql: """
                    UPDATE collection_items
                    SET position = position + ?
                    WHERE collection_id = ?
                    """,
                arguments: [maxPosition + 1, collectionID]
            )

            let statement = try db.makeStatement(
                sql: """
                    UPDATE collection_items
                    SET position = ?
                    WHERE collection_id = ? AND image_id = ?
                    """
            )
            for (index, row) in rows.enumerated() {
                let imageID: Int64 = row["image_id"]
                try statement.execute(arguments: [Int64(index), collectionID, imageID])
            }
        }
    }

    /// 位置が変わる範囲だけを2相で更新する。UNIQUE(collection_id, position) を保つ。
    private static func rewriteOrder(
        _ db: Database,
        collectionID: Int64,
        current: [Int64],
        ordered: [Int64]
    ) throws {
        guard current.count == ordered.count else { return }

        var lower = 0
        while lower < current.count, current[lower] == ordered[lower] {
            lower += 1
        }
        var upper = current.count - 1
        while upper >= lower, current[upper] == ordered[upper] {
            upper -= 1
        }
        guard lower <= upper else { return }

        try rewriteOrderFrom(
            db,
            collectionID: collectionID,
            currentCount: current.count,
            ordered: ordered,
            from: lower,
            through: upper
        )
    }

    /// 削除後の詰め直し。残った行を一度すべて一時領域へ逃がしてから連番を振る。
    private static func rewriteAll(
        _ db: Database,
        collectionID: Int64,
        currentCount: Int,
        ordered: [Int64]
    ) throws {
        let offset = Int64(currentCount) + 1
        try db.execute(
            sql: "UPDATE collection_items SET position = position + ? WHERE collection_id = ?",
            arguments: [offset, collectionID]
        )

        let statement = try db.makeStatement(
            sql: "UPDATE collection_items SET position = ? WHERE collection_id = ? AND image_id = ?"
        )
        for (index, imageID) in ordered.enumerated() {
            try statement.execute(arguments: [index, collectionID, imageID])
        }
    }

    private static func rewriteOrderFrom(
        _ db: Database,
        collectionID: Int64,
        currentCount: Int,
        ordered: [Int64],
        from lower: Int,
        through upper: Int? = nil
    ) throws {
        let last = min(upper ?? (ordered.count - 1), ordered.count - 1)
        guard lower <= last else { return }

        // 既存のpositionと衝突しない一時領域へ逃がす。
        let offset = Int64(currentCount) + 1
        try db.execute(
            sql: """
                UPDATE collection_items
                SET position = position + ?
                WHERE collection_id = ? AND position BETWEEN ? AND ?
                """,
            arguments: [offset, collectionID, lower, last]
        )

        let statement = try db.makeStatement(
            sql: "UPDATE collection_items SET position = ? WHERE collection_id = ? AND image_id = ?"
        )
        for index in lower...last {
            try statement.execute(arguments: [index, collectionID, ordered[index]])
        }
    }
}

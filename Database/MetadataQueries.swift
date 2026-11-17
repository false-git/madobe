import Foundation
import GRDB

extension LibraryDatabase {
    func fetchMetadata(imageID: Int64) async throws -> ImageMetadataRecord? {
        try await pool.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT id, prompt, negative_prompt, seed, model, sampler,
                           steps, cfg_scale, loras, raw_parameters,
                           metadata_state, metadata_parser_version
                    FROM images
                    WHERE id = ?
                    """,
                arguments: [imageID]
            ) else {
                return nil
            }
            return Self.makeMetadataRecord(row)
        }
    }

    func fetchMetadataStateCounts() async throws -> [MetadataState: Int] {
        try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT metadata_state, COUNT(*) AS count
                    FROM images
                    GROUP BY metadata_state
                    """
            )
            var result: [MetadataState: Int] = [:]
            for row in rows {
                let raw: Int = row["metadata_state"]
                let count: Int = row["count"]
                if let state = MetadataState(rawValue: raw) {
                    result[state] = count
                }
            }
            return result
        }
    }

    func fetchPendingMetadataCount(reachableFolderIDs: Set<Int64>) async throws -> Int {
        guard !reachableFolderIDs.isEmpty else { return 0 }
        return try await pool.read { db in
            let placeholders = Array(repeating: "?", count: reachableFolderIDs.count)
                .joined(separator: ",")
            return try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(DISTINCT i.id)
                    FROM images i
                    JOIN image_files f ON f.image_id = i.id AND f.is_missing = 0
                    WHERE (i.metadata_state = 0 OR i.metadata_parser_version < ?)
                      AND f.folder_id IN (\(placeholders))
                    """,
                arguments: StatementArguments(
                    [Int64(MetadataParserVersion.current)] + Array(reachableFolderIDs)
                )
            ) ?? 0
        }
    }

    /// 到達可能なフォルダにある未処理画像の候補。同じ画像が複数ファイルを持つ場合は複数行。
    /// 再解析は新しい画像から進める（利用者が直近に追加した画像を先に表示できるようにする）。
    func fetchMetadataCandidates(
        limit: Int,
        reachableFolderIDs: Set<Int64>,
        beforeImageID: Int64 = .max
    ) async throws -> [MetadataCandidate] {
        guard limit > 0, !reachableFolderIDs.isEmpty else { return [] }
        return try await pool.read { db in
            let placeholders = Array(repeating: "?", count: reachableFolderIDs.count)
                .joined(separator: ",")
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT i.id AS image_id, i.format, f.path, f.folder_id,
                           i.metadata_parser_version
                    FROM images i
                    JOIN image_files f ON f.image_id = i.id AND f.is_missing = 0
                    WHERE (i.metadata_state = 0 OR i.metadata_parser_version < ?)
                      AND i.id < ?
                      AND f.folder_id IN (\(placeholders))
                    ORDER BY i.id DESC, f.id
                    LIMIT ?
                    """,
                arguments: StatementArguments(
                    [Int64(MetadataParserVersion.current), beforeImageID]
                        + Array(reachableFolderIDs)
                        + [Int64(limit)]
                )
            )

            return rows.map { row in
                let imageID: Int64 = row["image_id"]
                let format: String = row["format"]
                let path: String = row["path"]
                let folderID: Int64? = row["folder_id"]
                let parserVersion: Int = row["metadata_parser_version"]
                return MetadataCandidate(
                    imageID: imageID,
                    format: format,
                    path: path,
                    folderID: folderID,
                    parserVersion: parserVersion
                )
            }
        }
    }

    /// バックフィルの更新を1トランザクションで適用する。
    func updateMetadata(_ updates: [MetadataUpdate]) async throws -> Int {
        guard !updates.isEmpty else { return 0 }

        return try await pool.write { db in
            let statement = try db.makeStatement(sql: """
                UPDATE images
                SET prompt = ?, negative_prompt = ?, seed = ?, model = ?,
                    sampler = ?, steps = ?, cfg_scale = ?, loras = ?,
                    raw_parameters = ?, metadata_state = ?, metadata_parser_version = ?
                WHERE id = ?
                """)

            var changed = 0
            for update in updates {
                let metadata = update.metadata
                let arguments: StatementArguments = [
                    metadata?.prompt,
                    metadata?.negativePrompt,
                    metadata?.seed,
                    metadata?.model,
                    metadata?.sampler,
                    metadata?.steps,
                    metadata?.cfgScale,
                    update.lorasJSON,
                    metadata?.rawParameters,
                    update.state.rawValue,
                    MetadataParserVersion.current,
                    update.imageID,
                ]
                try statement.execute(arguments: arguments)
                changed += db.changesCount
            }
            return changed
        }
    }

    /// 走査中に、未処理だった既存画像へメタデータを補う。
    func updateMetadataIfPending(
        imageID: Int64,
        metadata: ParsedMetadata?,
        state: MetadataState
    ) async throws -> Bool {
        guard state != .pending else { return false }

        return try await pool.write { db in
            guard let currentStateValue = try Int.fetchOne(
                db,
                sql: "SELECT metadata_state FROM images WHERE id = ?",
                arguments: [imageID]
            ), currentStateValue == MetadataState.pending.rawValue else {
                return false
            }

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
                    state == .parsed ? LoraCoding.encode(metadata?.loras ?? []) : nil,
                    metadata?.rawParameters,
                    state.rawValue,
                    MetadataParserVersion.current,
                    imageID,
                ]
            )
            return db.changesCount > 0
        }
    }

    private static func makeMetadataRecord(_ row: Row) -> ImageMetadataRecord {
        let imageID: Int64 = row["id"]
        let prompt: String? = row["prompt"]
        let negativePrompt: String? = row["negative_prompt"]
        let seed: Int64? = row["seed"]
        let model: String? = row["model"]
        let sampler: String? = row["sampler"]
        let steps: Int? = row["steps"]
        let cfgScale: Double? = row["cfg_scale"]
        let lorasText: String? = row["loras"]
        let rawParameters: String? = row["raw_parameters"]
        let stateValue: Int = row["metadata_state"]
        let parserVersion: Int = row["metadata_parser_version"]

        return ImageMetadataRecord(
            imageID: imageID,
            prompt: prompt,
            negativePrompt: negativePrompt,
            seed: seed,
            model: model,
            sampler: sampler,
            steps: steps,
            cfgScale: cfgScale,
            loras: LoraCoding.decode(lorasText),
            rawParameters: rawParameters,
            state: MetadataState(rawValue: stateValue) ?? .pending,
            parserVersion: parserVersion
        )
    }
}

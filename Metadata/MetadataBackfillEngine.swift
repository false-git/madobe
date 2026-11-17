import Foundation

/// バックフィル1バッチ分の結果。
struct MetadataBackfillBatch: Equatable, Sendable {
    var updates: [MetadataUpdate] = []
    var skippedImageIDs: Set<Int64> = []
}

/// 既存画像のメタデータをバックグラウンドで埋める。
/// UIから切り離してあり、アプリのコーディネータとCLIベンチマークの両方から使う。
struct MetadataBackfillEngine: Sendable {
    let database: LibraryDatabase
    let batchSize: Int

    init(database: LibraryDatabase, batchSize: Int = 25) {
        self.database = database
        self.batchSize = max(1, batchSize)
    }

    func run(
        reachableFolderIDs: Set<Int64>,
        onProgress: @Sendable (MetadataBackfillStats) async -> Void = { _ in }
    ) async throws -> MetadataBackfillStats {
        var stats = MetadataBackfillStats()
        var cursor: Int64 = .max

        while !Task.isCancelled {
            let candidates = try await database.fetchMetadataCandidates(
                limit: batchSize,
                reachableFolderIDs: reachableFolderIDs,
                beforeImageID: cursor
            )
            guard !candidates.isEmpty else { break }

            cursor = candidates.map(\.imageID).min() ?? cursor
            let batch = await Task.detached(priority: .utility) {
                Self.makeBatch(from: candidates)
            }.value

            stats.skipped += batch.skippedImageIDs.count

            guard !batch.updates.isEmpty else {
                // 読み取り失敗や実ファイル不在で、この画像は次回以降に再試行する。
                // カーソルを進めて後続の画像を処理し、同じ行を無限に再試行しない。
                continue
            }

            let changed = try await database.updateMetadata(batch.updates)
            stats.processed += batch.updates.count
            stats.updated += changed
            await onProgress(stats)

            try Task.checkCancellation()
        }

        return stats
    }

    static func makeBatch(from candidates: [MetadataCandidate]) -> MetadataBackfillBatch {
        let grouped = Dictionary(grouping: candidates, by: \.imageID)
        var batch = MetadataBackfillBatch()

        for imageID in grouped.keys.sorted() {
            guard let files = grouped[imageID] else { continue }

            // 旧パーサ版の行は再解析。ここで読めなかった場合は何も書かず、
            // 既存の解析済み値と版数を保ったまま次回の候補に残す。
            let isReanalysis = files.contains {
                $0.parserVersion < MetadataParserVersion.current
            }

            if files.allSatisfy({ $0.format != "png" }) {
                batch.updates.append(MetadataUpdate(imageID: imageID, metadata: nil, state: .none))
                continue
            }

            var sawExistingFile = false
            var sawReadableFile = false

            for file in files where file.format == "png" {
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                sawExistingFile = true

                do {
                    let chunks = try PNGTextChunkReader.read(
                        at: URL(fileURLWithPath: file.path, isDirectory: false)
                    )
                    let extracted = MetadataExtractor.extract(from: chunks)
                    batch.updates.append(MetadataUpdate(
                        imageID: imageID,
                        metadata: extracted.metadata,
                        state: extracted.state
                    ))
                    sawReadableFile = true
                    break
                } catch {
                    continue
                }
            }

            if !sawReadableFile {
                if sawExistingFile && !isReanalysis {
                    batch.updates.append(MetadataUpdate(
                        imageID: imageID,
                        metadata: nil,
                        state: .failed
                    ))
                } else {
                    // 旧版の再解析失敗、または実ファイルが無い場合は pending のまま残す。
                    batch.skippedImageIDs.insert(imageID)
                }
            }
        }

        return batch
    }
}

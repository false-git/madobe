import Foundation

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
        var cursor: Int64 = 0

        while !Task.isCancelled {
            let candidates = try await database.fetchMetadataCandidates(
                limit: batchSize,
                reachableFolderIDs: reachableFolderIDs,
                afterImageID: cursor
            )
            guard !candidates.isEmpty else { break }

            cursor = candidates.map(\.imageID).max() ?? cursor
            let updates = await Task.detached(priority: .utility) {
                Self.makeUpdates(from: candidates)
            }.value

            guard !updates.isEmpty else {
                // 到達可能と判定したフォルダでもファイルが消えている場合がある。
                // カーソルを進めて後続の画像を処理し、同じ行を無限に再試行しない。
                stats.skipped += Set(candidates.map(\.imageID)).count
                continue
            }

            let changed = try await database.updateMetadata(updates)
            stats.processed += updates.count
            stats.updated += changed
            await onProgress(stats)

            try Task.checkCancellation()
        }

        return stats
    }

    static func makeUpdates(from candidates: [MetadataCandidate]) -> [MetadataUpdate] {
        let grouped = Dictionary(grouping: candidates, by: \.imageID)
        var updates: [MetadataUpdate] = []

        for imageID in grouped.keys.sorted() {
            guard let files = grouped[imageID] else { continue }

            if files.allSatisfy({ $0.format != "png" }) {
                updates.append(MetadataUpdate(imageID: imageID, metadata: nil, state: .none))
                continue
            }

            var sawExistingFile = false
            var sawReadableFile = false

            for file in files where file.format == "png" {
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                sawExistingFile = true

                do {
                    guard let text = try PNGTextChunkReader.parametersText(
                        at: URL(fileURLWithPath: file.path, isDirectory: false)
                    ), !text.isEmpty else {
                        updates.append(MetadataUpdate(
                            imageID: imageID,
                            metadata: nil,
                            state: .none
                        ))
                        sawReadableFile = true
                        break
                    }

                    updates.append(MetadataUpdate(
                        imageID: imageID,
                        metadata: A1111ParametersParser.parse(text),
                        state: .parsed
                    ))
                    sawReadableFile = true
                    break
                } catch {
                    continue
                }
            }

            if !sawReadableFile {
                if sawExistingFile {
                    updates.append(MetadataUpdate(
                        imageID: imageID,
                        metadata: nil,
                        state: .failed
                    ))
                }
                // ファイルが1つも存在しない場合は pending のまま残す。
            }
        }

        return updates
    }
}

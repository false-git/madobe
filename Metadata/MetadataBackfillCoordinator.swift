import Foundation
import Observation

/// アプリ起動中のメタデータ・バックフィルを制御する。
/// スキャン中は一時停止し、完了後に再開する。
@MainActor
@Observable
final class MetadataBackfillCoordinator {
    private let database: LibraryDatabase
    private let engine: MetadataBackfillEngine
    private var task: Task<Void, Never>?
    private var reachableFolderIDs: Set<Int64> = []
    private var isPaused = false

    private(set) var isRunning = false
    private(set) var processed = 0
    private(set) var total = 0
    private(set) var skipped = 0

    /// 検索結果など、バッチ完了後に更新したい場合に使う。
    var onBatchCompleted: (@MainActor () -> Void)?

    init(database: LibraryDatabase, batchSize: Int = 25) {
        self.database = database
        self.engine = MetadataBackfillEngine(database: database, batchSize: batchSize)
    }

    var progress: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(processed) / Double(total))
    }

    func updateReachableFolders(_ ids: Set<Int64>) {
        reachableFolderIDs = ids
    }

    func start(reachableFolderIDs ids: Set<Int64>? = nil) {
        if let ids {
            reachableFolderIDs = ids
        }
        guard !reachableFolderIDs.isEmpty else { return }
        guard task == nil else { return }

        isPaused = false
        task = Task { [weak self] in
            await self?.runLoop()
        }
    }

    func pause() {
        isPaused = true
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        if task == nil {
            start()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
        isPaused = false
    }

    private func runLoop() async {
        isRunning = true
        total = (try? await database.fetchPendingMetadataCount(
            reachableFolderIDs: reachableFolderIDs
        )) ?? 0
        processed = 0
        skipped = 0
        var cursor: Int64 = .max

        defer {
            isRunning = false
            task = nil
        }

        while !Task.isCancelled {
            if isPaused {
                try? await Task.sleep(for: .milliseconds(250))
                continue
            }

            let ids = reachableFolderIDs
            guard !ids.isEmpty else { break }

            let candidates = (try? await database.fetchMetadataCandidates(
                limit: 25,
                reachableFolderIDs: ids,
                beforeImageID: cursor
            )) ?? []
            guard !candidates.isEmpty else { break }

            cursor = candidates.map(\.imageID).min() ?? cursor
            let batch = await Task.detached(priority: .utility) {
                MetadataBackfillEngine.makeBatch(from: candidates)
            }.value

            skipped += batch.skippedImageIDs.count

            guard !batch.updates.isEmpty else {
                continue
            }

            _ = try? await database.updateMetadata(batch.updates)
            processed += batch.updates.count
            onBatchCompleted?()

            // メインアクターへ制御を返し、閲覧操作を止めない。
            await Task.yield()
        }
    }
}

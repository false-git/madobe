import Foundation

/// 既存データ修復の1回分の結果。
struct MissingRepairStats: Sendable, Equatable {
    var checked = 0
    var repaired = 0
    var confirmedMissing = 0
    var deferred = 0
}

/// 登録解除で missing になった旧データを、パスの実在確認で修復する。
/// UIから切り離してあり、テストとCLIからも同じ処理を使う。
struct MissingRepairEngine: Sendable {
    static let completionKey = "missing_repair_v1"

    let database: LibraryDatabase
    let batchSize: Int

    init(database: LibraryDatabase, batchSize: Int = 200) {
        self.database = database
        self.batchSize = max(1, batchSize)
    }

    func run(
        onProgress: @Sendable (MissingRepairStats) async -> Void = { _ in }
    ) async throws -> MissingRepairStats {
        var stats = MissingRepairStats()
        var cursor: Int64 = 0

        while !Task.isCancelled {
            try Task.checkCancellation()

            let candidates = try await database.fetchMissingRepairCandidates(
                afterFileID: cursor,
                limit: batchSize
            )
            guard !candidates.isEmpty else { break }
            cursor = candidates.map(\.fileID).max() ?? cursor

            let checks = await Task.detached(priority: .utility) {
                Self.check(candidates)
            }.value

            var presentIDs: [Int64] = []
            for check in checks {
                switch check.outcome {
                case .present:
                    presentIDs.append(check.fileID)
                case .confirmedMissing:
                    stats.confirmedMissing += 1
                case .deferred:
                    stats.deferred += 1
                }
            }

            if !presentIDs.isEmpty {
                stats.repaired += try await database.markMissingRepairFilesPresent(presentIDs)
            }
            stats.checked += candidates.count

            await onProgress(stats)
            try Task.checkCancellation()
        }

        if stats.deferred == 0 {
            try Task.checkCancellation()
            try await database.setAppStateValue(
                ISO8601Timestamp.now(),
                forKey: Self.completionKey
            )
        }

        return stats
    }

    private enum Outcome: Sendable {
        case present
        case confirmedMissing
        case deferred
    }

    private struct Check: Sendable {
        let fileID: Int64
        let outcome: Outcome
    }

    private static func check(_ candidates: [MissingRepairCandidate]) -> [Check] {
        let fileManager = FileManager.default

        return candidates.map { candidate in
            let url = URL(fileURLWithPath: candidate.path, isDirectory: false)
            let parent = url.deletingLastPathComponent()
            var isDirectory: ObjCBool = false

            // 親ディレクトリが無い場合は「未確認」。NAS未接続の可能性があるため触らない。
            guard fileManager.fileExists(
                atPath: parent.path,
                isDirectory: &isDirectory
            ), isDirectory.boolValue else {
                return Check(fileID: candidate.fileID, outcome: .deferred)
            }

            isDirectory = false
            let isFile = fileManager.fileExists(
                atPath: candidate.path,
                isDirectory: &isDirectory
            ) && !isDirectory.boolValue

            return Check(
                fileID: candidate.fileID,
                outcome: isFile ? .present : .confirmedMissing
            )
        }
    }
}

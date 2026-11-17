import Foundation

struct UnregisteredMissingStats: Sendable, Equatable {
    var checked = 0
    var present = 0
    var confirmedMissing = 0
    var updated = 0
    var deferred = 0
}

/// 登録フォルダ外（`folder_id` が NULL）のファイル行について、実体の不在を確認する。
/// ボリュームルートが到達できない場合は変更しない（NAS未マウント対策）。
struct UnregisteredMissingEngine: Sendable {
    let database: LibraryDatabase
    let batchSize: Int

    init(database: LibraryDatabase, batchSize: Int = 200) {
        self.database = database
        self.batchSize = max(1, batchSize)
    }

    func run() async throws -> UnregisteredMissingStats {
        var stats = UnregisteredMissingStats()
        var cursor: Int64 = 0

        while !Task.isCancelled {
            try Task.checkCancellation()

            let candidates = try await database.fetchUnregisteredLiveCandidates(
                afterFileID: cursor,
                limit: batchSize
            )
            guard !candidates.isEmpty else { break }
            cursor = candidates.map(\.fileID).max() ?? cursor

            let checks = await Task.detached(priority: .utility) {
                Self.check(candidates)
            }.value

            stats.checked += candidates.count
            stats.present += checks.present
            stats.confirmedMissing += checks.missingFileIDs.count
            stats.deferred += checks.deferred

            if !checks.missingFileIDs.isEmpty {
                stats.updated += try await database.markUnregisteredFilesMissing(
                    checks.missingFileIDs
                )
            }

            try Task.checkCancellation()
        }

        return stats
    }

    private struct Checks: Sendable {
        var missingFileIDs: [Int64] = []
        var present = 0
        var deferred = 0
    }

    private static func check(_ candidates: [MissingRepairCandidate]) -> Checks {
        let fileManager = FileManager.default
        var checks = Checks()

        for candidate in candidates {
            let url = URL(fileURLWithPath: candidate.path, isDirectory: false)
            let exists = fileManager.fileExists(atPath: candidate.path)

            if exists {
                // ファイルとしてもディレクトリとしても存在する行は触らない。
                // ディレクトリへの置き換わりも安全側に倒す。
                checks.present += 1
                continue
            }

            let parent = url.deletingLastPathComponent().path
            if PathReachability.isReachableDirectory(parent)
                || PathReachability.hasReachableVolumeRoot(for: candidate.path) {
                checks.missingFileIDs.append(candidate.fileID)
            } else {
                checks.deferred += 1
            }
        }

        return checks
    }
}

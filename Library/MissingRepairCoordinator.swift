import Foundation
import Observation

/// アプリ起動中に、登録解除で missing になった旧データを一度だけ修復する。
@MainActor
@Observable
final class MissingRepairCoordinator {
    enum State: Equatable, Sendable {
        case idle
        case running(checked: Int, repaired: Int)
        case completed(repaired: Int)
        case deferred(repaired: Int, deferred: Int)
        case failed(String)
    }

    private let database: LibraryDatabase
    private let engine: MissingRepairEngine
    private var task: Task<Void, Never>?

    private(set) var state: State = .idle

    /// 修復が1件以上あったときに1回だけ呼ぶ。呼び出し側で一覧と件数を更新する。
    var onRepaired: (@MainActor (MissingRepairStats) -> Void)?

    init(database: LibraryDatabase, batchSize: Int = 200) {
        self.database = database
        self.engine = MissingRepairEngine(database: database, batchSize: batchSize)
    }

    var isRunning: Bool {
        if case .running = state {
            return true
        }
        return false
    }

    func start() {
        guard task == nil else { return }
        if case .completed = state { return }

        task = Task { [weak self] in
            await self?.run()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if isRunning {
            state = .idle
        }
    }

    private func run() async {
        let interval = PerformanceLog.signposter.beginInterval("missing.repair")
        defer {
            PerformanceLog.signposter.endInterval("missing.repair", interval)
            task = nil
        }

        do {
            if try await database.fetchAppStateValue(
                forKey: MissingRepairEngine.completionKey
            ) != nil {
                state = .completed(repaired: 0)
                return
            }

            state = .running(checked: 0, repaired: 0)
            let stats = try await engine.run { [weak self] stats in
                await MainActor.run {
                    self?.state = .running(
                        checked: stats.checked,
                        repaired: stats.repaired
                    )
                }
            }

            if stats.repaired > 0 {
                onRepaired?(stats)
            }

            if stats.deferred > 0 {
                state = .deferred(
                    repaired: stats.repaired,
                    deferred: stats.deferred
                )
            } else {
                state = .completed(repaired: stats.repaired)
            }

            if PerformanceLog.isEnabled {
                PerformanceLog.logger.info(
                    "missing.repair checked=\(stats.checked, privacy: .public) repaired=\(stats.repaired, privacy: .public) confirmedMissing=\(stats.confirmedMissing, privacy: .public) deferred=\(stats.deferred, privacy: .public)"
                )
            }
        } catch is CancellationError {
            state = .idle
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

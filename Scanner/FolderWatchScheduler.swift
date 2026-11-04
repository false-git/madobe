import Foundation

/// FSEventsのイベントをフォルダ単位でまとめ、デバウンス後に走査要求を出す。
/// 全体走査は最短30秒間隔。待機中の変更は捨てずに保持する。
@MainActor
final class FolderWatchScheduler {
    typealias ScanHandler = @MainActor (Int64, FolderChangeSet) -> Void

    private struct State {
        var change = FolderChangeSet()
        var debounceTask: Task<Void, Never>?
        var maxWaitTask: Task<Void, Never>?
        var cooldownTask: Task<Void, Never>?
        var cooldownUntil: ContinuousClock.Instant?
    }

    private let debounce: Duration
    private let maxWait: Duration
    private let fullScanCooldown: Duration
    private let onScanRequested: ScanHandler
    private var states: [Int64: State] = [:]

    init(
        debounce: Duration = .seconds(2),
        maxWait: Duration = .seconds(10),
        fullScanCooldown: Duration = .seconds(30),
        onScanRequested: @escaping ScanHandler
    ) {
        self.debounce = debounce
        self.maxWait = maxWait
        self.fullScanCooldown = fullScanCooldown
        self.onScanRequested = onScanRequested
    }

    func noteEvents(
        folderID: Int64,
        folderPath: String,
        events: [FolderWatchEvent]
    ) {
        guard let classified = FolderWatchClassifier.classify(
            folderPath: folderPath,
            events: events
        ) else {
            return
        }

        var state = states[folderID] ?? State()
        state.change.merge(classified)
        let debounceDuration = debounce
        let maxWaitDuration = maxWait

        state.debounceTask?.cancel()
        state.debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: debounceDuration)
            guard !Task.isCancelled, let self else { return }
            self.emit(folderID: folderID)
        }

        if state.maxWaitTask == nil {
            state.maxWaitTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: maxWaitDuration)
                guard !Task.isCancelled, let self else { return }
                self.emit(folderID: folderID)
            }
        }

        if let cooldownUntil = state.cooldownUntil,
           cooldownUntil > ContinuousClock.now,
           state.cooldownTask == nil {
            scheduleCooldown(folderID: folderID, until: cooldownUntil, state: &state)
        }

        states[folderID] = state
    }

    func cancel(folderID: Int64) {
        guard var state = states.removeValue(forKey: folderID) else { return }
        state.debounceTask?.cancel()
        state.maxWaitTask?.cancel()
        state.cooldownTask?.cancel()
    }

    func stop() {
        for (_, var state) in states {
            state.debounceTask?.cancel()
            state.maxWaitTask?.cancel()
            state.cooldownTask?.cancel()
        }
        states.removeAll()
    }

    private func emit(folderID: Int64) {
        guard var state = states[folderID] else { return }

        state.debounceTask?.cancel()
        state.debounceTask = nil
        state.maxWaitTask?.cancel()
        state.maxWaitTask = nil

        guard !state.change.isEmpty else {
            states[folderID] = state
            return
        }

        if state.change.requiresFullScan {
            let now = ContinuousClock.now
            if let cooldownUntil = state.cooldownUntil, cooldownUntil > now {
                if state.cooldownTask == nil {
                    scheduleCooldown(
                        folderID: folderID,
                        until: cooldownUntil,
                        state: &state
                    )
                }
                states[folderID] = state
                return
            }
            state.cooldownUntil = now.advanced(by: fullScanCooldown)
        }

        state.cooldownTask?.cancel()
        state.cooldownTask = nil

        let change = state.change
        state.change = FolderChangeSet()
        states[folderID] = state
        onScanRequested(folderID, change)
    }

    private func scheduleCooldown(
        folderID: Int64,
        until: ContinuousClock.Instant,
        state: inout State
    ) {
        let delay = ContinuousClock.now.duration(to: until)
        state.cooldownTask = Task { @MainActor [weak self] in
            guard delay > .zero else {
                self?.emit(folderID: folderID)
                return
            }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.emit(folderID: folderID)
        }
    }
}

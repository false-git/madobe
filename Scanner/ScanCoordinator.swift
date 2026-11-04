import Foundation

enum ScanCoordinatorError: Error, LocalizedError, Sendable {
    case folderNotPersisted(String)

    var errorDescription: String? {
        switch self {
        case .folderNotPersisted(let path):
            return "DBに登録されていないフォルダです: \(path)"
        }
    }
}

/// 登録フォルダ1つを走査し、DBへ登録する。M2-2では初回登録のみ。
/// 差分・missing・移動の判定はM2-3で追加する。
struct ScanCoordinator: Sendable {
    let database: LibraryDatabase
    let walker: FolderWalker
    let concurrencyOverride: Int?

    init(
        database: LibraryDatabase,
        walker: FolderWalker = FolderWalker(),
        concurrency: Int? = nil
    ) {
        self.database = database
        self.walker = walker
        self.concurrencyOverride = concurrency
    }

    func scan(folder: FolderRecord) -> AsyncThrowingStream<ScanCoordinatorEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task(priority: .utility) {
                guard let folderID = folder.id else {
                    continuation.finish(throwing: ScanCoordinatorError.folderNotPersisted(folder.path))
                    return
                }

                let clock = ContinuousClock()
                let totalStart = clock.now
                var summary = ScanSummary()
                var progress = ScanProgress(phase: .enumerating)
                let folderURL = URL(fileURLWithPath: folder.path, isDirectory: true)
                let concurrency = concurrencyOverride ?? ScanSettings.hashConcurrency(for: folderURL)
                let batchSize = ScanSettings.batchSize(for: concurrency)
                var batch: [ScannedFile] = []

                func flush() async throws {
                    guard !batch.isEmpty else { return }

                    progress.phase = .hashing
                    continuation.yield(.progress(progress))

                    let outcome = await Self.prepare(batch, concurrency: concurrency)
                    summary.hashWorkDuration += outcome.hashDuration
                    summary.errorCount += outcome.failures.count
                    summary.filesHashed += outcome.prepared.count
                    progress.filesHashed = summary.filesHashed
                    progress.errorCount = summary.errorCount

                    if !outcome.prepared.isEmpty {
                        progress.phase = .writing
                        continuation.yield(.progress(progress))

                        let writeStart = clock.now
                        let insertSummary = try await database.insertScannedFiles(
                            outcome.prepared.map { $0.insert(folderID: folderID) }
                        )
                        summary.writeDuration += writeStart.duration(to: clock.now)
                        summary.insertedImages += insertSummary.insertedImages
                        summary.insertedFiles += insertSummary.insertedFiles
                        summary.duplicateContents += insertSummary.duplicateContents
                        summary.skippedExistingPaths += insertSummary.skippedExistingPaths
                    }

                    progress.phase = .enumerating
                    progress.insertedImages = summary.insertedImages
                    progress.insertedFiles = summary.insertedFiles
                    progress.duplicateContents = summary.duplicateContents
                    progress.skippedExistingPaths = summary.skippedExistingPaths
                    progress.errorCount = summary.errorCount
                    continuation.yield(.progress(progress))
                    batch.removeAll(keepingCapacity: true)
                }

                do {
                    for try await event in walker.walk(folder: folderURL) {
                        try Task.checkCancellation()

                        switch event {
                        case .file(let file):
                            summary.filesSeen += 1
                            progress.filesSeen = summary.filesSeen
                            progress.currentPath = file.path
                            batch.append(file)

                            if batch.count >= batchSize {
                                try await flush()
                            } else {
                                continuation.yield(.progress(progress))
                            }

                        case .completed(let walkSummary):
                            summary.enumerateDuration = walkSummary.duration
                            summary.errorCount += walkSummary.errorCount
                            summary.cancelled = !walkSummary.completed
                            progress.errorCount = summary.errorCount
                        }
                    }

                    try await flush()
                } catch is CancellationError {
                    summary.cancelled = true
                } catch {
                    continuation.finish(throwing: error)
                    return
                }

                summary.totalDuration = totalStart.duration(to: clock.now)
                progress.phase = .finished
                progress.currentPath = nil
                continuation.yield(.progress(progress))
                continuation.yield(.completed(summary))
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Preparation

    private struct PreparedScanFile: Sendable {
        let file: ScannedFile
        let sha256: String
        let width: Int
        let height: Int
        let format: String
        let stat: FileStat

        func insert(folderID: Int64) -> ScanFileInsert {
            ScanFileInsert(
                folderID: folderID,
                path: file.path,
                fileName: file.fileName,
                size: stat.size,
                mtime: stat.mtime,
                sortKey: file.sortKey,
                sha256: sha256,
                width: width,
                height: height,
                format: format
            )
        }
    }

    private struct PrepareFailure: Sendable {
        let path: String
        let reason: String
    }

    private struct PrepareBatchOutcome: Sendable {
        var prepared: [PreparedScanFile] = []
        var failures: [PrepareFailure] = []
        var hashDuration: Duration = .zero
    }

    private enum PrepareOutcome: Sendable {
        case success(PreparedScanFile, Duration)
        case failure(PrepareFailure, Duration)
    }

    private static func prepare(
        _ files: [ScannedFile],
        concurrency: Int
    ) async -> PrepareBatchOutcome {
        var outcome = PrepareBatchOutcome()
        var index = 0

        while index < files.count {
            let end = min(index + concurrency, files.count)
            let chunk = Array(files[index..<end])

            await withTaskGroup(of: PrepareOutcome.self) { group in
                for file in chunk {
                    group.addTask {
                        Self.prepareOne(file)
                    }
                }

                for await result in group {
                    switch result {
                    case .success(let prepared, let duration):
                        outcome.prepared.append(prepared)
                        outcome.hashDuration += duration
                    case .failure(let failure, let duration):
                        outcome.failures.append(failure)
                        outcome.hashDuration += duration
                    }
                }
            }

            index = end
        }

        return outcome
    }

    private static func prepareOne(_ file: ScannedFile) -> PrepareOutcome {
        let start = ContinuousClock.now

        for _ in 0..<2 {
            do {
                let hash = try ContentHasher.hash(url: file.url)
                guard let properties = ImagePropertiesReader.read(url: file.url) else {
                    return .failure(
                        PrepareFailure(path: file.path, reason: "画像を読み込めません"),
                        start.duration(to: .now)
                    )
                }

                let after = try FileStat.read(at: file.url)
                guard after == hash.stat else {
                    continue
                }

                let prepared = PreparedScanFile(
                    file: file,
                    sha256: hash.sha256,
                    width: properties.width,
                    height: properties.height,
                    format: properties.format,
                    stat: after
                )
                return .success(prepared, start.duration(to: .now))
            } catch ContentHasherError.fileChanged {
                continue
            } catch {
                return .failure(
                    PrepareFailure(path: file.path, reason: error.localizedDescription),
                    start.duration(to: .now)
                )
            }
        }

        return .failure(
            PrepareFailure(path: file.path, reason: "読み取り中にファイルが変更されました"),
            start.duration(to: .now)
        )
    }
}

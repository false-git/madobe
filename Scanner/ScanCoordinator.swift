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

/// 登録フォルダ1つを走査する。
/// 高速パス（path + size + mtime）、内容ハッシュ、missing、移動の統合まで行う。
struct ScanCoordinator: Sendable {
    typealias WalkProvider = @Sendable (URL) -> AsyncThrowingStream<FolderWalkEvent, Error>

    /// URLResourceValues と getattrlistbulk で mtime の表現が微妙に違うため、
    /// 高速パスでは1ms未満の差を同一とみなす。
    private static let mtimeTolerance = 0.001

    let database: LibraryDatabase
    let walkProvider: WalkProvider
    let concurrencyOverride: Int?
    let allowsMassMissing: Bool

    init(
        database: LibraryDatabase,
        walker: FolderWalker = FolderWalker(strategy: ScanSettings.walkerStrategy),
        concurrency: Int? = nil,
        allowsMassMissing: Bool = false
    ) {
        self.init(
            database: database,
            walkProvider: { walker.walk(folder: $0) },
            concurrency: concurrency,
            allowsMassMissing: allowsMassMissing
        )
    }

    init(
        database: LibraryDatabase,
        walkProvider: @escaping WalkProvider,
        concurrency: Int? = nil,
        allowsMassMissing: Bool = false
    ) {
        self.database = database
        self.walkProvider = walkProvider
        self.concurrencyOverride = concurrency
        self.allowsMassMissing = allowsMassMissing
    }

    func scan(folder: FolderRecord) -> AsyncThrowingStream<ScanCoordinatorEvent, Error> {
        scan(folder: folder, scope: .folder(folder.path))
    }

    func scan(
        folder: FolderRecord,
        scope: ScanScope
    ) -> AsyncThrowingStream<ScanCoordinatorEvent, Error> {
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
                let folderURL: URL
                let existingFiles: [ExistingFileRecord]
                do {
                    switch scope {
                    case .folder(let path):
                        folderURL = URL(fileURLWithPath: path, isDirectory: true)
                        existingFiles = try await database.fetchFiles(folderID: folderID)
                    case .directory(let path):
                        folderURL = URL(fileURLWithPath: path, isDirectory: true)
                        existingFiles = try await database.fetchFiles(
                            folderID: folderID,
                            underPath: path
                        )
                    case .files(let paths):
                        folderURL = URL(fileURLWithPath: folder.path, isDirectory: true)
                        existingFiles = try await database.fetchFiles(
                            folderID: folderID,
                            paths: paths
                        )
                    }
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
                let concurrency = concurrencyOverride ?? ScanSettings.hashConcurrency(for: folderURL)
                let batchSize = ScanSettings.batchSize(for: concurrency)
                let existingByPath = Dictionary(
                    uniqueKeysWithValues: existingFiles.map { ($0.path, $0) }
                )

                var seenPaths = Set<String>()
                var unchangedActions: [ScanFileAction] = []
                var pendingFiles: [ScannedFile] = []
                var walkSummary: FolderWalkSummary?

                func updateProgress() {
                    progress.filesSeen = summary.filesSeen
                    progress.filesHashed = summary.filesHashed
                    progress.unchangedFiles = summary.unchangedFiles
                    progress.updatedFiles = summary.updatedFiles
                    progress.relinkedFiles = summary.relinkedFiles
                    progress.insertedImages = summary.insertedImages
                    progress.insertedFiles = summary.insertedFiles
                    progress.duplicateContents = summary.duplicateContents
                    progress.missingFiles = summary.missingFiles
                    progress.movedFiles = summary.movedFiles
                    progress.errorCount = summary.errorCount
                }

                func flush() async throws {
                    let unchanged = unchangedActions
                    unchangedActions.removeAll(keepingCapacity: true)
                    let pending = pendingFiles
                    pendingFiles.removeAll(keepingCapacity: true)

                    guard !unchanged.isEmpty || !pending.isEmpty else { return }

                    var actions = unchanged

                    if !pending.isEmpty {
                        progress.phase = .hashing
                        continuation.yield(.progress(progress))

                        let outcome = await Self.prepare(pending, concurrency: concurrency)
                        summary.hashWorkDuration += outcome.hashDuration
                        summary.errorCount += outcome.failures.count
                        summary.filesHashed += outcome.prepared.count
                        progress.filesHashed = summary.filesHashed
                        progress.errorCount = summary.errorCount

                        for prepared in outcome.prepared {
                            let insert = prepared.insert(folderID: folderID)
                            if let existing = existingByPath[prepared.file.path] {
                                actions.append(.updated(fileID: existing.fileID, file: insert))
                            } else {
                                actions.append(.inserted(insert))
                            }
                        }
                    }

                    progress.phase = .writing
                    continuation.yield(.progress(progress))

                    let writeStart = clock.now
                    let applied = try await database.applyScanBatch(actions)
                    summary.writeDuration += writeStart.duration(to: clock.now)
                    summary.unchangedFiles += applied.unchangedFiles
                    summary.updatedFiles += applied.updatedFiles
                    summary.relinkedFiles += applied.relinkedFiles
                    summary.insertedImages += applied.insertedImages
                    summary.insertedFiles += applied.insertedFiles
                    summary.duplicateContents += applied.duplicateContents
                    summary.newFileIDs.append(contentsOf: applied.insertedFileIDs)

                    progress.phase = .enumerating
                    updateProgress()
                    continuation.yield(.progress(progress))
                }

                func process(file: ScannedFile) async throws {
                    summary.filesSeen += 1
                    seenPaths.insert(file.path)
                    progress.currentPath = file.path

                    if let existing = existingByPath[file.path],
                       existing.size == file.size,
                       abs(existing.mtime - file.mtime) < Self.mtimeTolerance {
                        if existing.isMissing {
                            unchangedActions.append(.unchanged(
                                fileID: existing.fileID,
                                folderID: folderID
                            ))
                        } else {
                            summary.unchangedFiles += 1
                        }
                    } else {
                        pendingFiles.append(file)
                    }

                    updateProgress()
                    if unchangedActions.count + pendingFiles.count >= batchSize {
                        try await flush()
                    } else {
                        continuation.yield(.progress(progress))
                    }
                }

                do {
                    if case .files(let paths) = scope {
                        let fileStart = clock.now
                        let files = Self.scannedFiles(from: paths)
                        for file in files {
                            try Task.checkCancellation()
                            try await process(file: file)
                        }
                        summary.enumerateDuration = fileStart.duration(to: clock.now)
                        walkSummary = FolderWalkSummary(
                            filesSeen: files.count,
                            errorCount: 0,
                            completed: true,
                            duration: summary.enumerateDuration
                        )
                        try await flush()
                    } else {
                        for try await event in walkProvider(folderURL) {
                            try Task.checkCancellation()

                            switch event {
                            case .file(let file):
                                try await process(file: file)

                            case .completed(let value):
                                walkSummary = value
                                summary.enumerateDuration = value.duration
                                summary.errorCount += value.errorCount
                                summary.cancelled = !value.completed
                                progress.errorCount = summary.errorCount
                            }
                        }
                        try await flush()
                    }
                } catch is CancellationError {
                    summary.cancelled = true
                } catch {
                    continuation.finish(throwing: error)
                    return
                }

                do {
                    let enumerationCompleted = walkSummary?.completed == true
                    let enumerationClean = (walkSummary?.errorCount ?? 1) == 0
                    let supportsMissing: Bool
                    if case .files = scope {
                        supportsMissing = false
                    } else {
                        supportsMissing = true
                    }
                    let canMarkMissing = supportsMissing
                        && enumerationCompleted
                        && enumerationClean
                        && !summary.cancelled

                    if supportsMissing, canMarkMissing {
                        progress.phase = .missing
                        updateProgress()
                        continuation.yield(.progress(progress))

                        let missingCandidates = existingFiles.filter {
                            !$0.isMissing && !seenPaths.contains($0.path)
                        }
                        let liveCount = existingFiles.filter { !$0.isMissing }.count

                        if !allowsMassMissing,
                           liveCount >= 50,
                           missingCandidates.count * 2 >= liveCount {
                            summary.missingSkippedForSafety = true
                        } else {
                            summary.missingFiles = try await database.markFilesMissing(
                                missingCandidates.map(\.fileID)
                            )
                        }
                        progress.missingFiles = summary.missingFiles
                    } else if supportsMissing {
                        summary.missingSkippedForIncompleteScan = true
                    }

                    progress.phase = .reconciling
                    updateProgress()
                    continuation.yield(.progress(progress))

                    if !summary.newFileIDs.isEmpty {
                        summary.movedFiles = try await database.coalesceMoves(
                            newFileIDs: summary.newFileIDs
                        )
                        progress.movedFiles = summary.movedFiles
                    }

                    if !summary.cancelled, scope.isFullFolder {
                        if canMarkMissing {
                            let errorMessage = summary.missingSkippedForSafety
                                ? "大量のファイルが見つかりません。NASの接続を確認してください。"
                                : nil
                            try await database.updateFolderScanStatus(
                                folderID: folderID,
                                lastScannedAt: ISO8601Timestamp.now(),
                                error: errorMessage
                            )
                        } else {
                            try await database.updateFolderScanStatus(
                                folderID: folderID,
                                lastScannedAt: folder.lastScannedAt,
                                error: "走査を完了できませんでした。missing判定は行っていません。"
                            )
                        }
                    }
                } catch {
                    continuation.finish(throwing: error)
                    return
                }

                summary.totalDuration = totalStart.duration(to: clock.now)
                progress.phase = .finished
                progress.currentPath = nil
                updateProgress()
                continuation.yield(.progress(progress))
                continuation.yield(.completed(summary))
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func scannedFiles(from paths: [String]) -> [ScannedFile] {
        var result: [ScannedFile] = []
        for path in paths {
            let url = URL(fileURLWithPath: path, isDirectory: false)
            guard ScanRules.isSupported(url), !ScanRules.isHidden(url) else { continue }
            guard let stat = try? FileStat.read(at: url) else { continue }
            let normalized = PathNormalizer.filePath(url)
            result.append(ScannedFile(
                url: url,
                path: normalized,
                fileName: url.lastPathComponent,
                size: stat.size,
                mtime: stat.mtime,
                sortKey: SortKey.make(from: normalized)
            ))
        }
        return result
    }

    // MARK: - Preparation

    private struct PreparedScanFile: Sendable {
        let file: ScannedFile
        let sha256: String
        let width: Int
        let height: Int
        let format: String
        let mediaType: MediaType
        let durationMS: Int64?
        let metadata: ParsedMetadata?
        let metadataState: MetadataState
        let metadataParserVersion: Int
        let stat: FileStat

        func insert(folderID: Int64) -> ScanFileInsert {
            ScanFileInsert(
                folderID: folderID,
                path: file.path,
                fileName: file.fileName,
                size: stat.size,
                mtime: stat.mtime,
                sortKey: file.sortKey,
                nameSortKey: SortKey.make(fromName: file.fileName),
                sha256: sha256,
                width: width,
                height: height,
                format: format,
                mediaType: mediaType,
                durationMS: durationMS,
                metadata: metadata,
                metadataState: metadataState,
                metadataParserVersion: metadataParserVersion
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
                        await Self.prepareOne(file)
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

    private static func readMetadata(
        at url: URL,
        format: String
    ) -> (metadata: ParsedMetadata?, state: MetadataState) {
        guard format == "png" else {
            return (nil, .none)
        }

        do {
            guard let text = try PNGTextChunkReader.parametersText(at: url),
                  !text.isEmpty else {
                return (nil, .none)
            }
            return (A1111ParametersParser.parse(text), .parsed)
        } catch {
            return (nil, .failed)
        }
    }

    private static func prepareOne(_ file: ScannedFile) async -> PrepareOutcome {
        let start = ContinuousClock.now

        for _ in 0..<2 {
            do {
                let hash = try ContentHasher.hash(url: file.url)

                let width: Int
                let height: Int
                let format: String
                let mediaType: MediaType
                let durationMS: Int64?
                let metadata: ParsedMetadata?
                let metadataState: MetadataState
                let metadataParserVersion: Int

                if ScanRules.isVideo(file.url) {
                    guard let properties = await VideoPropertiesReader.read(url: file.url) else {
                        return .failure(
                            PrepareFailure(path: file.path, reason: "動画を読み込めません"),
                            start.duration(to: .now)
                        )
                    }
                    width = properties.width
                    height = properties.height
                    format = properties.format
                    mediaType = .video
                    durationMS = properties.durationMS
                    metadata = nil
                    metadataState = .none
                    metadataParserVersion = 0
                } else {
                    guard let properties = ImagePropertiesReader.read(url: file.url) else {
                        return .failure(
                            PrepareFailure(path: file.path, reason: "画像を読み込めません"),
                            start.duration(to: .now)
                        )
                    }
                    width = properties.width
                    height = properties.height
                    format = properties.format
                    mediaType = .image
                    durationMS = nil
                    let parsed = readMetadata(at: file.url, format: properties.format)
                    metadata = parsed.metadata
                    metadataState = parsed.state
                    metadataParserVersion = MetadataParserVersion.current
                }

                let after = try FileStat.read(at: file.url)
                guard after == hash.stat else {
                    continue
                }

                let prepared = PreparedScanFile(
                    file: file,
                    sha256: hash.sha256,
                    width: width,
                    height: height,
                    format: format,
                    mediaType: mediaType,
                    durationMS: durationMS,
                    metadata: metadata,
                    metadataState: metadataState,
                    metadataParserVersion: metadataParserVersion,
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

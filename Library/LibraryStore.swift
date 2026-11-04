import AppKit
import Foundation
import Observation

/// メインウィンドウの状態。DBの読み込み、フォルダ登録、スキャン、絞り込みを持つ。
@MainActor
@Observable
final class LibraryStore {
    private(set) var database: LibraryDatabase?
    private(set) var service: LibraryService?
    private(set) var openError: String?

    var filter: LibraryFilter = .all
    private(set) var items: [LibraryItem] = []
    private(set) var folders: [FolderRecord] = []
    var selectedImageID: Int64?

    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var unreachableFolderIDs: Set<Int64> = []
    private(set) var scanProgress: ScanProgress?
    private(set) var lastScanSummary: ScanSummary?
    private(set) var isScanning = false

    private var scanTask: Task<Void, Never>?
    private var queuedFolders: [FolderRecord] = []
    private var didStart = false
    private var lastItemReload = Date.distantPast

    var cellWidth: Double {
        didSet {
            let clamped = Self.clampCellWidth(cellWidth)
            if clamped != cellWidth {
                cellWidth = clamped
                return
            }
            UserDefaults.standard.set(cellWidth, forKey: AppSettings.gridCellWidthKey)
        }
    }

    init(databaseURL: URL? = DatabaseLocation.databaseURL) {
        let storedWidth = UserDefaults.standard.double(forKey: AppSettings.gridCellWidthKey)
        cellWidth = storedWidth == 0
            ? AppSettings.defaultGridCellWidth
            : Self.clampCellWidth(storedWidth)

        guard let databaseURL else { return }

        let start = ContinuousClock.now
        do {
            let database = try LibraryDatabase(url: databaseURL)
            self.database = database
            self.service = LibraryService(database: database)
            if PerformanceLog.isEnabled {
                let milliseconds = PerformanceLog.milliseconds(start.duration(to: .now))
                PerformanceLog.logger.info("library.open \(milliseconds, privacy: .public)ms")
            }
        } catch {
            self.openError = String(describing: error)
        }
    }

    static var preview: LibraryStore {
        LibraryStore(databaseURL: nil)
    }

    // MARK: - Lifecycle

    func start() async {
        guard !didStart else { return }
        didStart = true
        guard service != nil else { return }

        await refreshFolders()
        await refreshReachability()
        await reloadItems()
    }

    // MARK: - Items and folders

    func selectFilter(_ newFilter: LibraryFilter) {
        guard filter != newFilter else { return }
        filter = newFilter
        selectedImageID = nil
        Task { await reloadItems() }
    }

    func select(_ item: LibraryItem?) {
        selectedImageID = item?.id
    }

    var selectedItem: LibraryItem? {
        guard let selectedImageID else { return nil }
        return items.first(where: { $0.id == selectedImageID })
    }

    func sourceURL(for item: LibraryItem) -> URL? {
        guard isSourceAvailable(item), let sourcePath = item.sourcePath else {
            return nil
        }
        return URL(fileURLWithPath: sourcePath, isDirectory: false)
    }

    func isSourceAvailable(_ item: LibraryItem) -> Bool {
        guard !item.isMissing else { return false }
        guard let folderID = item.sourceFolderID else { return true }
        return !unreachableFolderIDs.contains(folderID)
    }

    func reloadItems() async {
        guard let service else { return }

        isLoading = true
        defer { isLoading = false }

        let interval = PerformanceLog.signposter.beginInterval("library.query")
        let start = ContinuousClock.now
        do {
            let fetched = try await service.fetchItems(filter: filter)
            items = fetched
            if let selectedImageID, !fetched.contains(where: { $0.id == selectedImageID }) {
                self.selectedImageID = nil
            }
        } catch is CancellationError {
            // 画面遷移や再読み込みで中断されただけ。
        } catch {
            errorMessage = error.localizedDescription
        }
        PerformanceLog.signposter.endInterval("library.query", interval)
        if PerformanceLog.isEnabled {
            let milliseconds = PerformanceLog.milliseconds(start.duration(to: .now))
            PerformanceLog.logger.info("library.query \(milliseconds, privacy: .public)ms")
        }
    }

    private func refreshFolders() async {
        guard let service else { return }
        do {
            folders = try await service.fetchFolders()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshReachability() async {
        let folders = self.folders
        guard !folders.isEmpty else {
            unreachableFolderIDs = []
            return
        }

        let unreachable = await Task.detached(priority: .utility) { () -> Set<Int64> in
            var result = Set<Int64>()
            for folder in folders {
                guard let id = folder.id else { continue }
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(
                    atPath: folder.path,
                    isDirectory: &isDirectory
                )
                if !exists || !isDirectory.boolValue {
                    result.insert(id)
                }
            }
            return result
        }.value

        unreachableFolderIDs = unreachable
    }

    // MARK: - Folder registration

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "登録"
        panel.message = "画像を含むフォルダを登録"

        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await addFolders(urls) }
    }

    func addFolders(_ urls: [URL]) async {
        guard let service else { return }

        var added: [FolderRecord] = []
        var knownPaths = folders.map(\.path)

        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                errorMessage = "フォルダではありません: \(url.lastPathComponent)"
                continue
            }

            let path = PathNormalizer.folderPath(url)
            if knownPaths.contains(where: { Self.overlaps(path, $0) }) {
                errorMessage = "すでに登録されているフォルダと重複します: \(url.lastPathComponent)"
                continue
            }

            do {
                let folder = try await service.addFolder(path: url.path)
                added.append(folder)
                knownPaths.append(folder.path)
            } catch {
                errorMessage = error.localizedDescription
            }
        }

        await refreshFolders()

        if let first = added.first, let id = first.id {
            filter = .folder(id)
            selectedImageID = nil
        }
        await reloadItems()

        if !added.isEmpty {
            startScan(folders: added)
        }
    }

    func removeFolder(_ folder: FolderRecord) async {
        guard let service, let id = folder.id else { return }
        guard !isScanning else {
            errorMessage = "スキャン中はフォルダを登録解除できません。完了後にもう一度お試しください。"
            return
        }

        do {
            try await service.removeFolder(id: id)
            if case .folder(id) = filter {
                filter = .all
                selectedImageID = nil
            }
            unreachableFolderIDs.remove(id)
            await refreshFolders()
            await reloadItems()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Scanning

    func rescanAll() {
        startScan(folders: nil)
    }

    func rescan(_ folder: FolderRecord) {
        guard folders.contains(where: { $0.id == folder.id }) else { return }
        startScan(folders: [folder])
    }

    func cancelScan() {
        queuedFolders.removeAll()
        scanTask?.cancel()
    }

    func clearError() {
        errorMessage = nil
    }

    private func startScan(folders: [FolderRecord]?) {
        guard let database else { return }
        let targets = folders ?? self.folders
        guard !targets.isEmpty else { return }

        if isScanning {
            for folder in targets where !queuedFolders.contains(where: { $0.id == folder.id }) {
                queuedFolders.append(folder)
            }
            return
        }

        isScanning = true
        scanProgress = nil
        lastScanSummary = nil
        errorMessage = nil

        scanTask = Task { [weak self] in
            await self?.performScan(targets: targets, database: database)
        }
    }

    private func performScan(targets: [FolderRecord], database: LibraryDatabase) async {
        await refreshReachability()

        var allNewFileIDs: [Int64] = []
        var folderErrors: [String] = []
        var wasCancelled = false
        var lastReportedSeen = 0

        for folder in targets {
            if Task.isCancelled {
                wasCancelled = true
                break
            }
            if let id = folder.id, unreachableFolderIDs.contains(id) {
                continue
            }

            let coordinator = ScanCoordinator(
                database: database,
                walker: FolderWalker(strategy: ScanSettings.walkerStrategy)
            )

            do {
                for try await event in coordinator.scan(folder: folder) {
                    if Task.isCancelled { break }

                    switch event {
                    case .progress(let progress):
                        let phaseChanged = scanProgress?.phase != progress.phase
                        if phaseChanged || progress.filesSeen - lastReportedSeen >= 50 {
                            scanProgress = progress
                            lastReportedSeen = progress.filesSeen
                        }
                        await reloadItemsIfNeeded()

                    case .completed(let summary):
                        lastScanSummary = summary
                        allNewFileIDs.append(contentsOf: summary.newFileIDs)
                    }
                }
            } catch is CancellationError {
                wasCancelled = true
                break
            } catch {
                folderErrors.append("\(folder.label ?? folder.path): \(error.localizedDescription)")
            }

            await refreshFolders()
            await reloadItemsIfNeeded(force: true)
        }

        if !allNewFileIDs.isEmpty {
            _ = try? await database.coalesceMoves(newFileIDs: allNewFileIDs)
        }

        await refreshFolders()
        await refreshReachability()
        await reloadItemsIfNeeded(force: true)

        if !folderErrors.isEmpty {
            errorMessage = folderErrors.joined(separator: "\n")
        }

        isScanning = false
        scanProgress = nil
        scanTask = nil

        if folderErrors.isEmpty, unreachableFolderIDs.isEmpty, !wasCancelled {
            await ThumbnailDiskCache.shared.removeLegacyCacheIfNeeded()
        }

        if !queuedFolders.isEmpty {
            let validIDs = Set(folders.compactMap(\.id))
            let queued = queuedFolders.filter { folder in
                folder.id.map(validIDs.contains) ?? false
            }
            queuedFolders = []
            if !queued.isEmpty {
                startScan(folders: queued)
            }
        }
    }

    private func reloadItemsIfNeeded(force: Bool = false) async {
        let now = Date()
        guard force || now.timeIntervalSince(lastItemReload) >= 1.0 else { return }
        lastItemReload = now
        await reloadItems()
    }

    // MARK: - Grid size

    func setCellWidth(_ width: Double) {
        cellWidth = Self.clampCellWidth(width)
    }

    func increaseGridSize() {
        setCellWidth(cellWidth + AppSettings.gridCellWidthStep)
    }

    func decreaseGridSize() {
        setCellWidth(cellWidth - AppSettings.gridCellWidthStep)
    }

    private static func clampCellWidth(_ width: Double) -> Double {
        min(max(width, AppSettings.minGridCellWidth), AppSettings.maxGridCellWidth)
    }

    private static func overlaps(_ path: String, _ other: String) -> Bool {
        path == other
            || path.hasPrefix(other + "/")
            || other.hasPrefix(path + "/")
    }
}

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

    private(set) var query = LibraryQuery()
    var filter: LibraryFilter {
        get { query.filter }
        set { query.filter = newValue }
    }
    var sortOrder: LibrarySortOrder
    private let defaults: UserDefaults
    private let sessionShuffle = SessionShuffle()
    private var librarySortOrder: LibrarySortOrder
    private var collectionSortOrders: [Int64: LibrarySortOrder]
    private(set) var items: [LibraryItem] = []
    /// Finder表示のメニュー構築で使う。`items` の並び替えや評価変更では更新不要。
    private var itemsByID: [Int64: LibraryItem] = [:]
    private(set) var folders: [FolderRecord] = []
    private(set) var collapsedFolderGroupIDs: Set<String>
    private(set) var collections: [CollectionRecord] = []
    private(set) var tags: [TagRecord] = []
    private(set) var counts: [LibraryFilter: Int] = [:]
    private(set) var tagsRevision = 0
    private(set) var dataRevision = 0
    /// バックフィルで生成メタデータが更新された回数。開いているインスペクタ・ビューアの再取得に使う。
    private(set) var metadataRevision = 0
    private(set) var tagFocusRequest = 0
    private(set) var searchFocusRequest = 0
    private(set) var modelSuggestions: [String] = []
    private(set) var targetCollectionID: Int64?
    private(set) var feedback: TransientFeedback?
    private(set) var selection = SelectionState.empty

    var selectedImageIDs: Set<Int64> { selection.ids }
    var selectionAnchorID: Int64? { selection.anchorID }
    var primarySelectedImageID: Int64? { selection.primaryID }

    /// 現在の表示順で並べた選択画像ID。ドラッグや一括操作に使う。
    var orderedSelectionIDs: [Int64] {
        guard !selection.ids.isEmpty else { return [] }
        return items.compactMap { selection.ids.contains($0.id) ? $0.id : nil }
    }

    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var unreachableFolderIDs: Set<Int64> = []
    private(set) var scanProgress: ScanProgress?
    private(set) var lastScanSummary: ScanSummary?
    private(set) var isScanning = false
    private(set) var metadataBackfill: MetadataBackfillCoordinator?
    private(set) var missingRepair: MissingRepairCoordinator?
    private(set) var purgeState: MissingPurgeState = .idle
    private var folderWatcher: FolderWatcher?
    private var watchScheduler: FolderWatchScheduler?
    private var queuedFolderChanges: [Int64: FolderChangeSet] = [:]

    private var scanTask: Task<Void, Never>?
    private var unregisteredMissingTask: Task<Void, Never>?
    private var queuedFolders: [FolderRecord] = []
    private var didStart = false
    private var lastItemReload = Date.distantPast
    private var reloadGeneration = 0
    private var countsGeneration = 0
    private var searchTask: Task<Void, Never>?
    private var feedbackClearTask: Task<Void, Never>?
    private var liveFilePaths: [Int64: [String]] = [:]
    private var liveFilePathsTask: Task<Void, Never>?
    private var liveFilePathsGeneration = 0
    private var filePathsByImageID: [Int64: [ImageFilePath]] = [:]
    private var filePathsAccessOrder: [Int64] = []
    private let filePathsCacheLimit = 64
    private var missingConfirmationInFlight: Set<String> = []

    var cellWidth: Double {
        didSet {
            let clamped = Self.clampCellWidth(cellWidth)
            if clamped != cellWidth {
                cellWidth = clamped
                return
            }
            defaults.set(cellWidth, forKey: AppSettings.gridCellWidthKey)
        }
    }

    init(
        databaseURL: URL? = DatabaseLocation.databaseURL,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        collapsedFolderGroupIDs = Set(
            defaults.stringArray(
                forKey: AppSettings.folderSidebarCollapsedGroupsKey
            ) ?? []
        )
        targetCollectionID = defaults
            .string(forKey: AppSettings.targetCollectionIDKey)
            .flatMap(Int64.init)

        let storedSort = defaults.string(forKey: AppSettings.librarySortOrderKey)
        let loadedSort = storedSort.flatMap(LibrarySortOrder.init(rawValue:))
        let resolvedSort = (loadedSort == .manual ? .fileName : loadedSort) ?? .fileName
        librarySortOrder = resolvedSort
        sortOrder = resolvedSort
        collectionSortOrders = Self.loadCollectionSortOrders(defaults: defaults)

        let storedWidth = defaults.double(forKey: AppSettings.gridCellWidthKey)
        cellWidth = storedWidth == 0
            ? AppSettings.defaultGridCellWidth
            : Self.clampCellWidth(storedWidth)

        guard let databaseURL else { return }

        let start = ContinuousClock.now
        do {
            let database = try LibraryDatabase(url: databaseURL)
            self.database = database
            self.service = LibraryService(database: database)
            self.metadataBackfill = MetadataBackfillCoordinator(database: database)
            self.missingRepair = MissingRepairCoordinator(database: database)

            let scheduler = FolderWatchScheduler { [weak self] folderID, changeSet in
                self?.applyFolderChanges(folderID: folderID, changeSet: changeSet)
            }
            let watcher = FolderWatcher()
            watcher.onEvents = { [weak scheduler] folderID, folderPath, events in
                scheduler?.noteEvents(
                    folderID: folderID,
                    folderPath: folderPath,
                    events: events
                )
            }
            self.watchScheduler = scheduler
            self.folderWatcher = watcher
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
        await refreshTags()
        await refreshCollections()
        await refreshReachability()
        await reloadItems()
        await refreshCounts()
        startMetadataBackfill()
        startMissingRepair()
        startUnregisteredMissingCheck()
        refreshFolderWatchers()
    }

    // MARK: - Items and folders

    /// Listのselectionバインディングから呼ばれる。selectionが戻らないよう、
    /// フィルタだけは同期的に更新し、DBの再読込をバックグラウンドで行う。
    func selectFilter(_ newFilter: LibraryFilter) {
        guard filter != newFilter else { return }
        applyFilterState(newFilter)
        Task { await reloadItems() }
    }

    /// スライドショーのコレクション遷移など、読み込み完了を待ちたい場合に使う。
    func applyFilter(_ newFilter: LibraryFilter) async {
        guard filter != newFilter else { return }
        applyFilterState(newFilter)
        await reloadItems()
    }

    private func applyFilterState(_ newFilter: LibraryFilter) {
        filter = newFilter
        selection = .empty

        if case .collection(let id) = newFilter {
            sortOrder = collectionSortOrders[id] ?? .manual
        } else {
            sortOrder = librarySortOrder
        }
    }

    // MARK: - Search

    var searchText: String { query.searchText }

    var isSearchActive: Bool { query.isActive }

    func setSearchText(_ text: String) {
        let clamped = String(text.prefix(200))
        guard query.searchText != clamped else { return }
        query.searchText = clamped
        selection = .empty
        scheduleSearchReload()
    }

    func applySearchTextNow() {
        searchTask?.cancel()
        Task { await reloadItems() }
    }

    func applySearchFilters(
        model: String?,
        seed: Int64?,
        loraName: String?,
        minimumRating: Int?
    ) {
        let newModel = normalizedOptionalText(model)
        let newLora = normalizedOptionalText(loraName)
        let newRating = minimumRating.flatMap { value in
            value > 0 ? min(max(value, 1), 5) : nil
        }

        guard query.model != newModel
            || query.seed != seed
            || query.loraName != newLora
            || query.minimumRating != newRating else {
            return
        }

        query.model = newModel
        query.seed = seed
        query.loraName = newLora
        query.minimumRating = newRating
        selection = .empty
        searchTask?.cancel()
        Task { await reloadItems() }
    }

    func clearSearch() {
        guard query.isActive else { return }
        query.searchText = ""
        query.model = nil
        query.seed = nil
        query.loraName = nil
        query.minimumRating = nil
        selection = .empty
        searchTask?.cancel()
        Task { await reloadItems() }
    }

    func requestSearchFocus() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.title == "Madobe" })
            ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
        searchFocusRequest += 1
    }

    func refreshModels() async {
        guard let service else { return }
        modelSuggestions = (try? await service.fetchModels()) ?? []
    }

    private func scheduleSearchReload() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.reloadItems()
        }
    }

    private func normalizedOptionalText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Target collection and feedback

    var targetCollection: CollectionRecord? {
        guard let targetCollectionID else { return nil }
        return collections.first(where: { $0.id == targetCollectionID })
    }

    func setTargetCollection(_ collection: CollectionRecord?) {
        let newID = collection?.id
        guard targetCollectionID != newID else { return }
        targetCollectionID = newID
        saveTargetCollectionID()

        if let collection {
            showFeedback(
                "「\(collection.name)」を追加先に設定しました。",
                style: .info
            )
        } else {
            showFeedback("追加先を解除しました。", style: .info)
        }
    }

    func toggleTargetCollection(_ collection: CollectionRecord) {
        guard let id = collection.id else { return }
        if targetCollectionID == id {
            setTargetCollection(nil)
        } else {
            setTargetCollection(collection)
        }
    }

    func isTargetCollection(_ collection: CollectionRecord) -> Bool {
        targetCollectionID != nil && targetCollectionID == collection.id
    }

    @discardableResult
    func addToTargetCollection(
        _ imageIDs: [Int64],
        feedbackDuration: Duration = .milliseconds(2500)
    ) async -> TargetAddOutcome {
        guard let targetCollection else { return .noTarget }
        guard !imageIDs.isEmpty else {
            return .failed("追加する画像がありません。")
        }
        guard let result = await addImages(imageIDs, to: targetCollection) else {
            let message = errorMessage ?? "コレクションへ追加できませんでした。"
            showFeedback(message, style: .error, duration: feedbackDuration)
            return .failed(message)
        }

        let message: String
        if result.added > 0, result.skipped > 0 {
            message = "「\(targetCollection.name)」に\(result.added)枚追加、\(result.skipped)枚は追加済み"
        } else if result.added > 0 {
            message = "「\(targetCollection.name)」に\(result.added)枚追加しました"
        } else {
            message = "「\(targetCollection.name)」には追加済みです"
        }

        showFeedback(
            message,
            style: result.added > 0 ? .success : .info,
            duration: feedbackDuration
        )
        return .added(
            collectionName: targetCollection.name,
            added: result.added,
            skipped: result.skipped
        )
    }

    func showFeedback(
        _ message: String,
        style: TransientFeedback.Style = .success,
        duration: Duration = .milliseconds(2500)
    ) {
        feedbackClearTask?.cancel()
        let item = TransientFeedback(message: message, style: style)
        feedback = item

        feedbackClearTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            guard self?.feedback?.id == item.id else { return }
            self?.feedback = nil
        }
    }

    func dismissFeedback() {
        feedbackClearTask?.cancel()
        feedbackClearTask = nil
        feedback = nil
    }

    private func saveTargetCollectionID() {
        if let targetCollectionID {
            defaults.set(String(targetCollectionID), forKey: AppSettings.targetCollectionIDKey)
        } else {
            defaults.removeObject(forKey: AppSettings.targetCollectionIDKey)
        }
    }

    private func validateTargetCollection() {
        guard let targetCollectionID else { return }
        guard collections.contains(where: { $0.id == targetCollectionID }) else {
            self.targetCollectionID = nil
            saveTargetCollectionID()
            return
        }
    }

    /// スライドショーの「次のコレクションへ」に使う。最後は先頭へ戻る。
    func nextCollectionID() -> Int64? {
        collectionIDsAfterCurrent().first
    }

    /// 現在のコレクションより後ろのコレクションIDを、サイドバー順で返す。
    /// 空のコレクションを飛ばすために複数候補を返す。
    func collectionIDsAfterCurrent() -> [Int64] {
        guard case .collection(let currentID) = filter,
              collections.count > 1,
              let index = collections.firstIndex(where: { $0.id == currentID }) else {
            return []
        }

        return (1..<collections.count).compactMap { offset in
            collections[(index + offset) % collections.count].id
        }
    }

    var isSortEnabled: Bool {
        switch filter {
        case .recentlyAdded, .recentlyViewed:
            return false
        default:
            return true
        }
    }

    var availableSortOrders: [LibrarySortOrder] {
        if case .collection = filter {
            return [
                .manual, .fileName,
                .addedAt, .addedAtAscending,
                .fileDate, .fileDateAscending,
                .rating, .random,
            ]
        }
        return [
            .fileName,
            .addedAt, .addedAtAscending,
            .fileDate, .fileDateAscending,
            .rating, .random,
        ]
    }

    /// Pickerのselectionバインディングから呼ばれる。選択値が戻らないよう同期更新する。
    func setSortOrder(_ order: LibrarySortOrder) {
        guard applySortOrderState(order) else { return }
        Task { await reloadItems() }
    }

    /// 読み込み完了を待ちたい場合に使う。
    func applySortOrder(_ order: LibrarySortOrder) async {
        guard applySortOrderState(order) else { return }
        await reloadItems()
    }

    private func applySortOrderState(_ order: LibrarySortOrder) -> Bool {
        var effective = order
        if order == .manual, !isCollectionFilter {
            effective = .fileName
        }

        if case .collection(let id) = filter {
            collectionSortOrders[id] = effective
            saveCollectionSortOrders()
        } else {
            librarySortOrder = effective
            defaults.set(effective.rawValue, forKey: AppSettings.librarySortOrderKey)
        }

        guard sortOrder != effective else { return false }
        sortOrder = effective
        return true
    }

    private var isCollectionFilter: Bool {
        if case .collection = filter {
            return true
        }
        return false
    }

    private static func loadCollectionSortOrders(
        defaults: UserDefaults
    ) -> [Int64: LibrarySortOrder] {
        guard let raw = defaults.dictionary(
            forKey: AppSettings.collectionSortOrdersKey
        ) as? [String: String] else {
            return [:]
        }

        var result: [Int64: LibrarySortOrder] = [:]
        for (key, value) in raw {
            guard let id = Int64(key),
                  let order = LibrarySortOrder(rawValue: value) else {
                continue
            }
            result[id] = order
        }
        return result
    }

    private func saveCollectionSortOrders() {
        let raw = Dictionary(
            uniqueKeysWithValues: collectionSortOrders.map {
                (String($0.key), $0.value.rawValue)
            }
        )
        defaults.set(raw, forKey: AppSettings.collectionSortOrdersKey)
    }

    func selectCollection(_ collection: CollectionRecord) {
        guard let id = collection.id else { return }
        selectFilter(.collection(id))
    }

    func select(_ item: LibraryItem?, modifiers: NSEvent.ModifierFlags = []) {
        guard let item else {
            selection = .empty
            return
        }

        let selectionModifiers: SelectionModifiers
        if modifiers.contains(.shift) {
            selectionModifiers = .range
        } else if modifiers.contains(.command) {
            selectionModifiers = .toggle
        } else {
            selectionModifiers = .replace
        }

        selection = SelectionModel.select(
            id: item.id,
            in: items.map(\.id),
            state: selection,
            modifiers: selectionModifiers
        )
    }

    func clearSelection() {
        selection = .empty
    }

    private func pruneSelection(using fetched: [LibraryItem]) {
        guard !selection.isEmpty else { return }

        let fetchedIDs = Set(fetched.map(\.id))
        var updated = selection
        updated.ids.formIntersection(fetchedIDs)

        if let anchorID = updated.anchorID, !fetchedIDs.contains(anchorID) {
            updated.anchorID = updated.primaryID
        }
        if let primaryID = updated.primaryID, !fetchedIDs.contains(primaryID) {
            updated.primaryID = fetched.first(where: { updated.ids.contains($0.id) })?.id
        }
        if updated.ids.isEmpty {
            updated = .empty
        }
        selection = updated
    }

    var selectedItem: LibraryItem? {
        guard let primaryID = selection.primaryID else { return nil }
        return items.first(where: { $0.id == primaryID })
    }

    func sourceURL(for item: LibraryItem) -> URL? {
        guard isSourceAvailable(item), let sourcePath = item.sourcePath else {
            return nil
        }
        return URL(fileURLWithPath: sourcePath, isDirectory: false)
    }

    /// 実在行があり、その代表ファイルのフォルダが未登録または到達可能なら使える。
    /// 画像単位の missing ではなく、実在行とフォルダの実行時状態で決める（SPEC §8.4）。
    func isSourceAvailable(_ item: LibraryItem) -> Bool {
        guard !item.isMissing, item.sourcePath != nil else { return false }
        guard let folderID = item.sourceFolderID else { return true }
        return !unreachableFolderIDs.contains(folderID)
    }

    /// ビューアで読み込めなかったファイルが、登録フォルダのルート到達時に
    /// 実際に存在しない場合だけ missing にする。デコード失敗では変更しない。
    @discardableResult
    func confirmMissingFromViewer(item: LibraryItem) async -> Bool {
        guard !item.isMissing,
              let sourcePath = item.sourcePath,
              !sourcePath.isEmpty,
              let folderID = item.sourceFolderID,
              isSourceAvailable(item),
              let folder = folders.first(where: { $0.id == folderID }),
              let service else {
            return false
        }

        let path = PathNormalizer.path(sourcePath)
        guard missingConfirmationInFlight.insert(path).inserted else {
            return false
        }
        defer { missingConfirmationInFlight.remove(path) }

        let interval = PerformanceLog.signposter.beginInterval("viewer.missingConfirm")
        defer { PerformanceLog.signposter.endInterval("viewer.missingConfirm", interval) }

        let rootPath = folder.path
        let isAbsent = await Task.detached(priority: .utility) { () -> Bool in
            var isDirectory: ObjCBool = false

            // 登録フォルダのルートが無い場合はNAS未マウントの可能性があるため触らない。
            guard FileManager.default.fileExists(atPath: rootPath, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  FileManager.default.isReadableFile(atPath: rootPath) else {
                return false
            }

            isDirectory = false
            let exists = FileManager.default.fileExists(
                atPath: path,
                isDirectory: &isDirectory
            )
            // 親ディレクトリが無い場合も、ルートが到達可能なら確認済みの不在とする。
            return !exists || isDirectory.boolValue
        }.value

        guard isAbsent else { return false }

        do {
            let changed = try await service.markPathsMissing([path])
            guard changed > 0 else { return false }
            await reloadItems()
            await refreshCounts()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func reloadItems() async {
        guard let service else { return }

        reloadGeneration += 1
        let generation = reloadGeneration
        let requestedQuery = query
        let requestedFilter = requestedQuery.filter
        let requestedSort = sortOrder

        isLoading = true
        defer {
            if generation == reloadGeneration {
                isLoading = false
            }
        }

        let interval = PerformanceLog.signposter.beginInterval("library.query")
        let start = ContinuousClock.now
        do {
            let fetched = try await service.fetchItems(
                query: requestedQuery,
                sort: requestedSort
            )
            guard generation == reloadGeneration,
                  query == requestedQuery,
                  sortOrder == requestedSort else {
                PerformanceLog.signposter.endInterval("library.query", interval)
                return
            }
            let ordered = Self.appliesShuffle(filter: requestedFilter, sort: requestedSort)
                ? sessionShuffle.shuffled(fetched)
                : fetched
            items = ordered
            itemsByID = Dictionary(
                uniqueKeysWithValues: ordered.map { ($0.imageID, $0) }
            )
            dataRevision &+= 1
            filePathsByImageID.removeAll(keepingCapacity: true)
            filePathsAccessOrder.removeAll(keepingCapacity: true)
            scheduleLiveFilePathsPrefetch(for: ordered)
            pruneSelection(using: ordered)
        } catch is CancellationError {
            // 画面遷移や再読み込みで中断されただけ。
        } catch {
            if generation == reloadGeneration {
                errorMessage = error.localizedDescription
            }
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

    /// 代表ファイルが複数ある画像だけ、Finder表示用の実在パスを先読みする。
    private func scheduleLiveFilePathsPrefetch(for items: [LibraryItem]) {
        let imageIDs = items
            .filter { $0.liveFileCount > 1 }
            .map(\.imageID)
        let limitedIDs = Array(imageIDs.prefix(128))

        liveFilePathsTask?.cancel()
        liveFilePathsGeneration += 1
        let generation = liveFilePathsGeneration

        let idSet = Set(limitedIDs)
        liveFilePaths = liveFilePaths.filter { idSet.contains($0.key) }

        guard !limitedIDs.isEmpty, let service else { return }

        liveFilePathsTask = Task { [weak self] in
            guard let self else { return }
            let fetched = (try? await service.fetchLiveFilePaths(
                imageIDs: limitedIDs
            )) ?? [:]
            guard !Task.isCancelled,
                  generation == self.liveFilePathsGeneration else {
                return
            }
            self.liveFilePaths = fetched
        }
    }

    /// Finder表示のメニュー構造を組み立てる。
    func finderRevealAction(for imageIDs: [Int64]) -> FinderRevealAction {
        FinderRevealPlan.make(
            targetImageIDs: imageIDs,
            itemsByID: itemsByID,
            livePathsByImageID: liveFilePaths,
            directoryExists: Self.isDirectory
        )
    }

    private static func isDirectory(path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(
            atPath: path,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue
    }

    /// インスペクタ用に、missingを含む全ファイルパスを返す。
    func filePaths(for imageID: Int64) async -> [ImageFilePath] {
        if let cached = filePathsByImageID[imageID] {
            touchFilePathsCache(imageID)
            return cached
        }

        guard let service else { return [] }
        let interval = PerformanceLog.signposter.beginInterval("inspector.paths")
        defer { PerformanceLog.signposter.endInterval("inspector.paths", interval) }
        do {
            let fetched = try await service.fetchFilePaths(imageIDs: [imageID])
            let paths = fetched[imageID] ?? []
            storeFilePaths(paths, for: imageID)
            return paths
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    private func storeFilePaths(_ paths: [ImageFilePath], for imageID: Int64) {
        filePathsByImageID[imageID] = paths
        touchFilePathsCache(imageID)

        while filePathsAccessOrder.count > filePathsCacheLimit {
            let evicted = filePathsAccessOrder.removeFirst()
            filePathsByImageID.removeValue(forKey: evicted)
        }
    }

    private func touchFilePathsCache(_ imageID: Int64) {
        filePathsAccessOrder.removeAll { $0 == imageID }
        filePathsAccessOrder.append(imageID)
    }

    /// インスペクタで missing のパス記録を1件削除する。
    /// 画像の最後の1行なら、DB側で `last_seen_path` を記録してから行を消す。
    @discardableResult
    func deleteMissingFileRecord(imageID: Int64, path: String) async -> Bool {
        guard let service else { return false }

        do {
            let result = try await service.deleteMissingFileRecord(
                imageID: imageID,
                path: path
            )
            guard result.deleted else {
                showFeedback("パスの記録を削除できませんでした", style: .info)
                return false
            }

            filePathsByImageID.removeValue(forKey: imageID)
            filePathsAccessOrder.removeAll { $0 == imageID }

            await reloadItems()
            await refreshCounts()
            showFeedback("パスの記録を削除しました", style: .success)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Missing purge

    var isPurgeSheetPresented: Bool {
        switch purgeState {
        case .preparing, .ready, .executing, .failed:
            return true
        case .idle:
            return false
        }
    }

    func beginMissingPurge() {
        switch purgeState {
        case .preparing, .ready, .executing:
            return
        case .idle, .failed:
            break
        }
        purgeState = .preparing
        Task { [weak self] in
            await self?.prepareMissingPurge()
        }
    }

    func cancelMissingPurge() {
        if case .executing = purgeState { return }
        purgeState = .idle
    }

    private func prepareMissingPurge() async {
        guard let service else {
            purgeState = .idle
            return
        }

        do {
            let candidates = try await service.fetchMissingPurgeCandidates()
            let folderPaths = Dictionary(
                uniqueKeysWithValues: folders.compactMap { folder in
                    folder.id.map { ($0, folder.path) }
                }
            )
            let plan = await MissingPurgePlanner.plan(
                candidates: candidates,
                folderPaths: folderPaths
            )

            guard case .preparing = purgeState else { return }

            if !plan.presentPaths.isEmpty {
                _ = try? await service.markPathsPresent(plan.presentPaths)
                await reloadItems()
                await refreshCounts()
            }

            guard case .preparing = purgeState else { return }
            purgeState = .ready(plan)
        } catch {
            guard case .preparing = purgeState else { return }
            purgeState = .failed(error.localizedDescription)
        }
    }

    @discardableResult
    func executeMissingPurge(_ plan: MissingPurgePlan) async -> Bool {
        guard case .ready(let currentPlan) = purgeState,
              currentPlan == plan,
              let service else {
            return false
        }

        purgeState = .executing
        do {
            let result = try await service.purgeMissingImages(plan.targets)

            for sha256 in result.sha256Values {
                await ThumbnailStore.shared.remove(sha256: sha256)
            }
            await ImageCache.shared.removeAll()

            await reloadItems()
            await refreshCollections()
            await refreshCounts()

            var message = "実体なし \(result.deletedImages)件を削除しました"
            var excluded: [String] = []
            if plan.excludedUnreachable > 0 {
                excluded.append("到達できないため \(plan.excludedUnreachable)件")
            }
            if plan.excludedPresent > 0 {
                excluded.append("実体ありのため \(plan.excludedPresent)件")
            }
            if !excluded.isEmpty {
                message += "（\(excluded.joined(separator: "、"))を対象外）"
            }
            showFeedback(message, style: .success)

            purgeState = .idle
            return true
        } catch {
            purgeState = .failed(error.localizedDescription)
            return false
        }
    }

    func refreshTags() async {
        guard let service else { return }
        do {
            tags = try await service.fetchTags()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshCollections() async {
        guard let service else { return }
        do {
            collections = try await service.fetchCollections()
            validateTargetCollection()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshCounts() async {
        guard let service else { return }
        guard !Task.isCancelled else { return }

        countsGeneration += 1
        let generation = countsGeneration
        var result: [LibraryFilter: Int] = [:]
        let fixedFilters: [LibraryFilter] = [
            .all,
            .favorites,
            .ratingAtLeast(4),
            .recentlyAdded,
            .recentlyViewed,
            .missing,
        ]

        for filter in fixedFilters {
            do {
                result[filter] = try await service.fetchCount(filter: filter)
            } catch is CancellationError {
                return
            } catch {
                // サイドバーの件数は補助情報。失敗しても一覧は維持する。
            }
        }

        for folder in folders {
            guard let id = folder.id else { continue }
            do {
                result[.folder(id)] = try await service.fetchCount(filter: .folder(id))
            } catch is CancellationError {
                return
            } catch {
                // 同上
            }
        }

        for tag in tags {
            guard let id = tag.id else { continue }
            do {
                result[.tag(id)] = try await service.fetchCount(filter: .tag(id))
            } catch is CancellationError {
                return
            } catch {
                // 同上
            }
        }

        if !collections.isEmpty {
            guard !Task.isCancelled else { return }
            let collectionCounts = (try? await service.fetchCollectionCounts()) ?? [:]
            for collection in collections {
                guard let id = collection.id else { continue }
                result[.collection(id)] = collectionCounts[id] ?? 0
            }
        }

        guard !Task.isCancelled, generation == countsGeneration else { return }
        counts = result
    }

    func count(for filter: LibraryFilter) -> Int {
        counts[filter] ?? 0
    }

    // MARK: - Folder sidebar groups

    func isFolderGroupExpanded(_ groupID: String) -> Bool {
        !collapsedFolderGroupIDs.contains(groupID)
    }

    func toggleFolderGroup(_ groupID: String) {
        guard !groupID.isEmpty else { return }
        if collapsedFolderGroupIDs.contains(groupID) {
            collapsedFolderGroupIDs.remove(groupID)
        } else {
            collapsedFolderGroupIDs.insert(groupID)
        }
        defaults.set(
            collapsedFolderGroupIDs.sorted(),
            forKey: AppSettings.folderSidebarCollapsedGroupsKey
        )
    }

    func requestTagInputFocus() {
        tagFocusRequest += 1
    }

    func tags(for imageID: Int64) async -> [TagRecord] {
        guard let service else { return [] }
        return (try? await service.fetchTags(forImageID: imageID)) ?? []
    }

    func imageMetadata(for imageID: Int64) async -> ImageMetadataRecord? {
        guard let service else { return nil }
        return try? await service.fetchMetadata(imageID: imageID)
    }

    // MARK: - Collections

    func collectionCount(for collection: CollectionRecord) -> Int {
        guard let id = collection.id else { return 0 }
        return count(for: .collection(id))
    }

    @discardableResult
    func createCollection(name: String) async -> CollectionRecord? {
        guard let service else { return nil }
        let normalized = PathNormalizer.collectionName(name)
        guard !normalized.isEmpty else {
            errorMessage = CollectionError.emptyName.localizedDescription
            return nil
        }
        guard !hasCollectionName(normalized) else {
            errorMessage = "同じ名前のコレクションがあります。"
            return nil
        }

        do {
            let collection = try await service.createCollection(name: normalized)
            await refreshCollections()
            await refreshCounts()
            return collection
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func renameCollection(_ collection: CollectionRecord, name: String) async {
        guard let service, let id = collection.id else { return }
        let normalized = PathNormalizer.collectionName(name)
        guard !normalized.isEmpty else {
            errorMessage = CollectionError.emptyName.localizedDescription
            return
        }
        guard !hasCollectionName(normalized, excluding: id) else {
            errorMessage = "同じ名前のコレクションがあります。"
            return
        }

        do {
            try await service.renameCollection(id: id, name: normalized)
            await refreshCollections()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteCollection(_ collection: CollectionRecord) async {
        guard let service, let id = collection.id else { return }
        let wasTarget = targetCollectionID == id

        do {
            try await service.deleteCollection(id: id)
            collectionSortOrders.removeValue(forKey: id)
            if wasTarget {
                targetCollectionID = nil
                saveTargetCollectionID()
                showFeedback("追加先を解除しました。", style: .info)
            }
            saveCollectionSortOrders()
            if case .collection(let currentID) = filter, currentID == id {
                filter = .all
                selection = .empty
                sortOrder = librarySortOrder
            }
            await refreshCollections()
            await reloadItems()
            await refreshCounts()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func addImages(
        _ imageIDs: [Int64],
        to collection: CollectionRecord
    ) async -> CollectionAddResult? {
        guard let service, let collectionID = collection.id else { return nil }

        do {
            let result = try await service.addImages(
                imageIDs,
                toCollection: collectionID
            )
            await refreshCollections()
            await refreshCounts()
            if case .collection(let currentID) = filter, currentID == collectionID {
                await reloadItems()
            }
            return result
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func addImagesToCurrentCollection(_ imageIDs: [Int64]) async {
        guard case .collection(let collectionID) = filter,
              let collection = collections.first(where: { $0.id == collectionID }) else {
            return
        }
        _ = await addImages(imageIDs, to: collection)
    }

    func moveImages(_ imageIDs: [Int64], toIndex index: Int) async {
        guard case .collection(let collectionID) = filter, let service else { return }
        guard !imageIDs.isEmpty else { return }

        do {
            _ = try await service.moveImages(
                inCollection: collectionID,
                moving: imageIDs,
                toIndex: index
            )
            await reloadItems()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func moveSelectedImages(by delta: Int) async {
        guard case .collection = filter,
              selectedImageIDs.count == 1,
              let imageID = primarySelectedImageID,
              let index = items.firstIndex(where: { $0.id == imageID }) else {
            return
        }
        let target = min(max(index + delta, 0), max(items.count - 1, 0))
        await moveImages([imageID], toIndex: target)
    }

    func removeImagesFromCurrentCollection(_ imageIDs: [Int64]) async {
        guard case .collection(let collectionID) = filter, let service else { return }
        guard !imageIDs.isEmpty else { return }

        do {
            _ = try await service.removeImages(imageIDs, fromCollection: collectionID)
            await refreshCounts()
            await reloadItems()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func hasCollectionName(_ normalizedName: String, excluding id: Int64? = nil) -> Bool {
        collections.contains { collection in
            collection.name == normalizedName && collection.id != id
        }
    }

    // MARK: - Ratings, favorites, tags

    func setRating(_ rating: Int, for imageID: Int64) async {
        guard let service else { return }
        let clamped = min(max(rating, 0), 5)
        do {
            try await service.setRating(imageID: imageID, rating: clamped)
            if let index = items.firstIndex(where: { $0.id == imageID }) {
                items[index].rating = clamped
            }
            await refreshCounts()
            if case .ratingAtLeast(let threshold) = filter, clamped < threshold {
                await reloadItems()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleFavorite(for imageID: Int64) async {
        guard let service else { return }
        let current = items.first(where: { $0.id == imageID })?.isFavorite ?? false
        let newValue = !current
        do {
            try await service.setFavorite(imageID: imageID, isFavorite: newValue)
            if let index = items.firstIndex(where: { $0.id == imageID }) {
                items[index].isFavorite = newValue
            }
            await refreshCounts()
            if case .favorites = filter, !newValue {
                await reloadItems()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addTag(name: String, to imageID: Int64) async {
        guard let service else { return }
        let normalized = PathNormalizer.tagName(name)
        guard !normalized.isEmpty else { return }

        do {
            let tag: TagRecord
            if let existing = tags.first(where: { $0.name == normalized }) {
                tag = existing
            } else {
                await refreshTags()
                if let existing = tags.first(where: { $0.name == normalized }) {
                    tag = existing
                } else {
                    tag = try await service.addTag(name: normalized)
                    tags.append(tag)
                    tags.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                }
            }

            guard let tagID = tag.id else { return }
            try await service.attachTag(imageID: imageID, tagID: tagID)
            tagsRevision += 1
            await refreshTags()
            await refreshCounts()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeTag(tagID: Int64, from imageID: Int64) async {
        guard let service else { return }
        do {
            try await service.detachTag(imageID: imageID, tagID: tagID)
            tagsRevision += 1
            await refreshCounts()
            if case .tag(let currentTagID) = filter, currentTagID == tagID {
                await reloadItems()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func recordView(imageID: Int64) async {
        guard let service else { return }
        let timestamp = ISO8601Timestamp.now()
        let current = items.first(where: { $0.id == imageID })
        let wasUnviewed = current?.lastViewedAt == nil

        do {
            try await service.markViewed(imageID: imageID, at: timestamp)
            if let index = items.firstIndex(where: { $0.id == imageID }) {
                items[index].lastViewedAt = timestamp
                items[index].viewCount += 1
            }

            if case .recentlyViewed = filter {
                items.sort {
                    ($0.lastViewedAt ?? "") > ($1.lastViewedAt ?? "")
                }
            }

            if wasUnviewed {
                await refreshCounts()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 指定時間表示された画像だけを「見た」として記録するためのタスク。
    /// 画面遷移やウィンドウクローズでキャンセルすると記録されない。
    func scheduleViewRecording(
        imageID: Int64,
        after delay: Duration = .milliseconds(500),
        onRecorded: @escaping @MainActor (Int64) -> Void = { _ in }
    ) -> Task<Void, Never> {
        Task {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await recordView(imageID: imageID)
            onRecorded(imageID)
        }
    }

    private var reachableFolderIDs: Set<Int64> {
        Set(folders.compactMap(\.id)).subtracting(unreachableFolderIDs)
    }

    private func startMetadataBackfill() {
        guard let metadataBackfill else { return }
        metadataBackfill.onBatchCompleted = { [weak self] in
            self?.metadataRevision &+= 1
        }
        metadataBackfill.updateReachableFolders(reachableFolderIDs)
        metadataBackfill.start()
    }

    private func startMissingRepair() {
        guard let missingRepair else { return }
        missingRepair.onRepaired = { [weak self] _ in
            Task { [weak self] in
                guard let self else { return }
                await self.reloadItems()
                await self.refreshCounts()
            }
        }
        missingRepair.start()
    }

    /// 登録解除などで folder_id が NULL のまま残った行の実体を確認する。
    /// ボリュームルートが到達可能なときだけ missing を確定する。
    private func startUnregisteredMissingCheck() {
        guard let database else { return }

        unregisteredMissingTask?.cancel()
        unregisteredMissingTask = Task { [weak self] in
            let engine = UnregisteredMissingEngine(database: database)
            guard let stats = try? await engine.run(),
                  stats.updated > 0,
                  !Task.isCancelled else {
                return
            }

            guard let self else { return }
            await self.reloadItems()
            await self.refreshCounts()

            if PerformanceLog.isEnabled {
                PerformanceLog.logger.info(
                    "missing.unregistered checked=\(stats.checked, privacy: .public) updated=\(stats.updated, privacy: .public) deferred=\(stats.deferred, privacy: .public)"
                )
            }
        }
    }

    func refreshReachability() async {
        let folders = self.folders
        guard !folders.isEmpty else {
            unreachableFolderIDs = []
            metadataBackfill?.updateReachableFolders([])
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
        metadataBackfill?.updateReachableFolders(reachableFolderIDs)
        refreshFolderWatchers()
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
        refreshFolderWatchers()

        if let first = added.first, let id = first.id {
            filter = .folder(id)
            selection = .empty
        }
        await reloadItems()
        await refreshCounts()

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
                selection = .empty
            }
            unreachableFolderIDs.remove(id)
            await refreshFolders()
            metadataBackfill?.updateReachableFolders(reachableFolderIDs)
            refreshFolderWatchers()
            await reloadItems()
            await refreshCounts()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Automatic folder watching

    private func refreshFolderWatchers() {
        guard let folderWatcher else { return }
        let reachable = folders.filter { folder in
            guard let id = folder.id else { return false }
            return !unreachableFolderIDs.contains(id)
        }
        folderWatcher.update(folders: reachable)
    }

    private func applyFolderChanges(
        folderID: Int64,
        changeSet: FolderChangeSet
    ) {
        guard let folder = folders.first(where: { $0.id == folderID }) else { return }
        guard !unreachableFolderIDs.contains(folderID) else { return }
        PerformanceLog.signposter.emitEvent("scan.fsevents")
        if PerformanceLog.isEnabled {
            PerformanceLog.logger.info(
                "scan.fsevents folder=\(folderID, privacy: .public) files=\(changeSet.files.count, privacy: .public) dirs=\(changeSet.directories.count, privacy: .public) full=\(changeSet.requiresFullScan, privacy: .public)"
            )
        }

        if isScanning {
            queuedFolderChanges[folderID, default: FolderChangeSet()].merge(changeSet)
            return
        }
        startAutoScan(folder: folder, changeSet: changeSet)
    }

    private func startAutoScan(
        folder: FolderRecord,
        changeSet: FolderChangeSet
    ) {
        guard let database else { return }
        guard !changeSet.isEmpty else { return }

        if isScanning {
            queuedFolderChanges[folder.id ?? -1, default: FolderChangeSet()].merge(changeSet)
            return
        }

        isScanning = true
        scanProgress = nil
        lastScanSummary = nil
        errorMessage = nil
        metadataBackfill?.pause()

        scanTask = Task { [weak self] in
            await self?.performAutoScan(
                folder: folder,
                changeSet: changeSet,
                database: database
            )
        }
    }

    private func performAutoScan(
        folder: FolderRecord,
        changeSet: FolderChangeSet,
        database: LibraryDatabase
    ) async {
        let interval = PerformanceLog.signposter.beginInterval("scan.auto")
        let startedAt = ContinuousClock.now
        defer {
            PerformanceLog.signposter.endInterval("scan.auto", interval)
            if PerformanceLog.isEnabled {
                let milliseconds = PerformanceLog.milliseconds(
                    startedAt.duration(to: .now)
                )
                PerformanceLog.logger.info(
                    "scan.auto \(milliseconds, privacy: .public)ms folder=\(folder.id ?? -1, privacy: .public) files=\(changeSet.files.count, privacy: .public) dirs=\(changeSet.directories.count, privacy: .public) full=\(changeSet.requiresFullScan, privacy: .public)"
                )
            }
        }

        let missingFiles = changeSet.missingFiles.filter {
            !FileManager.default.fileExists(atPath: $0)
        }
        if !missingFiles.isEmpty {
            _ = try? await database.markPathsMissing(Array(missingFiles))
        }
        for directory in changeSet.missingDirectories
        where !FileManager.default.fileExists(atPath: directory) {
            _ = try? await database.markUnderPathMissing(directory)
        }

        var scopes: [ScanScope] = []
        if changeSet.requiresFullScan {
            scopes = [.folder(folder.path)]
        } else {
            if !changeSet.files.isEmpty {
                scopes.append(.files(Array(changeSet.files)))
            }
            for directory in changeSet.directories
            where FileManager.default.fileExists(atPath: directory) {
                scopes.append(.directory(directory))
            }
        }

        var scanErrors: [String] = []
        for scope in scopes {
            if Task.isCancelled { break }
            let coordinator = ScanCoordinator(
                database: database,
                walker: FolderWalker(strategy: ScanSettings.walkerStrategy)
            )

            do {
                for try await event in coordinator.scan(folder: folder, scope: scope) {
                    if Task.isCancelled { break }
                    switch event {
                    case .progress(let progress):
                        scanProgress = progress
                        await reloadItemsIfNeeded()
                    case .completed(let summary):
                        lastScanSummary = summary
                    }
                }
            } catch is CancellationError {
                break
            } catch {
                scanErrors.append("\(folder.label ?? folder.path): \(error.localizedDescription)")
            }
        }

        if !scanErrors.isEmpty {
            errorMessage = scanErrors.joined(separator: "\n")
        }

        await refreshFolders()
        await refreshReachability()
        await reloadItemsIfNeeded(force: true)
        await refreshTags()
        await refreshCounts()
        refreshFolderWatchers()

        isScanning = false
        scanProgress = nil
        scanTask = nil
        metadataBackfill?.updateReachableFolders(reachableFolderIDs)
        metadataBackfill?.resume()
        metadataBackfill?.start()

        if !queuedFolders.isEmpty {
            let queued = queuedFolders
            queuedFolders = []
            startScan(folders: queued)
        } else if !queuedFolderChanges.isEmpty {
            let queued = queuedFolderChanges
            queuedFolderChanges.removeAll()
            if let first = queued.first,
               let folder = folders.first(where: { $0.id == first.key }) {
                startAutoScan(folder: folder, changeSet: first.value)
            }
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
        queuedFolderChanges.removeAll()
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
        metadataBackfill?.pause()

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
        await refreshTags()
        await refreshCounts()

        if !folderErrors.isEmpty {
            errorMessage = folderErrors.joined(separator: "\n")
        }

        isScanning = false
        scanProgress = nil
        scanTask = nil

        metadataBackfill?.updateReachableFolders(reachableFolderIDs)
        metadataBackfill?.resume()
        metadataBackfill?.start()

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
        } else if !queuedFolderChanges.isEmpty {
            let queued = queuedFolderChanges
            queuedFolderChanges.removeAll()
            if let first = queued.first,
               let folder = folders.first(where: { $0.id == first.key }) {
                startAutoScan(folder: folder, changeSet: first.value)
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

    private static func appliesShuffle(
        filter: LibraryFilter,
        sort: LibrarySortOrder
    ) -> Bool {
        guard sort == .random else { return false }
        switch filter {
        case .recentlyAdded, .recentlyViewed:
            return false
        default:
            return true
        }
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

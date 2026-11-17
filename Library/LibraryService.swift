import Foundation

/// DBとスキャナの窓口になるサービス層。M2-1ではDBクエリのみ。
actor LibraryService {
    private let database: LibraryDatabase

    init(database: LibraryDatabase) {
        self.database = database
    }

    func fetchItems(
        query: LibraryQuery,
        sort: LibrarySortOrder = .fileName
    ) async throws -> [LibraryItem] {
        try await database.fetchItems(query: query, sort: sort)
    }

    func fetchItems(
        filter: LibraryFilter,
        sort: LibrarySortOrder = .fileName
    ) async throws -> [LibraryItem] {
        try await database.fetchItems(filter: filter, sort: sort)
    }

    func fetchCount(query: LibraryQuery) async throws -> Int {
        try await database.fetchCount(query: query)
    }

    func fetchLiveFilePaths(imageIDs: [Int64]) async throws -> [Int64: [String]] {
        try await database.fetchLiveFilePaths(imageIDs: imageIDs)
    }

    func fetchFilePaths(imageIDs: [Int64]) async throws -> [Int64: [ImageFilePath]] {
        try await database.fetchFilePaths(imageIDs: imageIDs)
    }

    func markPathsMissing(_ paths: [String]) async throws -> Int {
        try await database.markPathsMissing(paths)
    }

    func markPathsPresent(_ paths: [String]) async throws -> Int {
        try await database.markPathsPresent(paths)
    }

    func deleteMissingFileRecord(
        imageID: Int64,
        path: String
    ) async throws -> MissingFileDeletionResult {
        try await database.deleteMissingFileRecord(imageID: imageID, path: path)
    }

    func fetchMissingPurgeCandidates() async throws -> [MissingPurgeCandidate] {
        try await database.fetchMissingPurgeCandidates()
    }

    func purgeMissingImages(
        _ targets: [MissingPurgeTarget]
    ) async throws -> MissingPurgeResult {
        try await database.purgeMissingImages(targets)
    }

    func fetchCount(filter: LibraryFilter) async throws -> Int {
        try await database.fetchCount(filter: filter)
    }

    func fetchModels() async throws -> [String] {
        try await database.fetchModels()
    }

    func fetchMetadata(imageID: Int64) async throws -> ImageMetadataRecord? {
        try await database.fetchMetadata(imageID: imageID)
    }

    func fetchCollections() async throws -> [CollectionRecord] {
        try await database.fetchCollections()
    }

    func createCollection(name: String) async throws -> CollectionRecord {
        try await database.createCollection(name: name)
    }

    func renameCollection(id: Int64, name: String) async throws {
        try await database.renameCollection(id: id, name: name)
    }

    func deleteCollection(id: Int64) async throws {
        try await database.deleteCollection(id: id)
    }

    func fetchCollectionCounts() async throws -> [Int64: Int] {
        try await database.fetchCollectionCounts()
    }

    func fetchCollectionImageIDs(collectionID: Int64) async throws -> Set<Int64> {
        try await database.fetchCollectionImageIDs(collectionID: collectionID)
    }

    func addImages(
        _ imageIDs: [Int64],
        toCollection collectionID: Int64
    ) async throws -> CollectionAddResult {
        try await database.addImages(imageIDs, toCollection: collectionID)
    }

    func moveImages(
        inCollection collectionID: Int64,
        moving imageIDs: [Int64],
        toIndex index: Int
    ) async throws -> [Int64] {
        try await database.moveImages(
            inCollection: collectionID,
            moving: imageIDs,
            toIndex: index
        )
    }

    func removeImages(
        _ imageIDs: [Int64],
        fromCollection collectionID: Int64
    ) async throws -> Int {
        try await database.removeImages(imageIDs, fromCollection: collectionID)
    }

    func fetchFolders() async throws -> [FolderRecord] {
        try await database.fetchFolders()
    }

    func addFolder(path: String, label: String? = nil) async throws -> FolderRecord {
        try await database.addFolder(path: path, label: label)
    }

    func removeFolder(id: Int64) async throws {
        try await database.removeFolder(id: id)
    }

    func fetchTags() async throws -> [TagRecord] {
        try await database.fetchTags()
    }

    func fetchTags(forImageID imageID: Int64) async throws -> [TagRecord] {
        try await database.fetchTags(forImageID: imageID)
    }

    func addTag(name: String) async throws -> TagRecord {
        try await database.addTag(name: name)
    }

    func attachTag(imageID: Int64, tagID: Int64) async throws {
        try await database.attachTag(imageID: imageID, tagID: tagID)
    }

    func detachTag(imageID: Int64, tagID: Int64) async throws {
        try await database.detachTag(imageID: imageID, tagID: tagID)
    }

    func setRating(imageID: Int64, rating: Int) async throws {
        try await database.setRating(imageID: imageID, rating: rating)
    }

    func setFavorite(imageID: Int64, isFavorite: Bool) async throws {
        try await database.setFavorite(imageID: imageID, isFavorite: isFavorite)
    }

    func markViewed(imageID: Int64, at timestamp: String) async throws {
        try await database.markViewed(imageID: imageID, at: timestamp)
    }
}

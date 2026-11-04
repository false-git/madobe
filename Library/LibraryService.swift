import Foundation

/// DBとスキャナの窓口になるサービス層。M2-1ではDBクエリのみ。
actor LibraryService {
    private let database: LibraryDatabase

    init(database: LibraryDatabase) {
        self.database = database
    }

    func fetchItems(filter: LibraryFilter) async throws -> [LibraryItem] {
        try await database.fetchItems(filter: filter)
    }

    func fetchCount(filter: LibraryFilter) async throws -> Int {
        try await database.fetchCount(filter: filter)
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

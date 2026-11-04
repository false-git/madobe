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

    func addTag(name: String) async throws -> TagRecord {
        try await database.addTag(name: name)
    }
}

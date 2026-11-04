import Foundation
import GRDB
import Testing
@testable import Madobe

struct TemporaryLibrary {
    let directory: URL
    let database: LibraryDatabase

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try LibraryDatabase(url: directory.appending(path: "library.sqlite"))
    }

    func cleanup() {
        try? database.pool.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

enum TestSupportError: Error {
    case missingRowID
}

@discardableResult
func insertImage(
    _ database: LibraryDatabase,
    sha256: String,
    width: Int = 10,
    height: Int = 10,
    format: String = "png",
    rating: Int = 0,
    isFavorite: Bool = false,
    addedAt: String = "2026-01-01T00:00:00.000Z",
    lastViewedAt: String? = nil,
    viewCount: Int = 0
) async throws -> Int64 {
    try await database.pool.write { db in
        let arguments: StatementArguments = [
            sha256, width, height, format, rating, isFavorite,
            addedAt, lastViewedAt, viewCount,
        ]
        try db.execute(sql: """
            INSERT INTO images
              (sha256, width, height, format, rating, is_favorite, added_at, last_viewed_at, view_count)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: arguments)
        return db.lastInsertedRowID
    }
}

@discardableResult
func insertFile(
    _ database: LibraryDatabase,
    imageID: Int64,
    path: String,
    folderID: Int64? = nil,
    size: Int64 = 100,
    mtime: Double = 1_000,
    isMissing: Bool = false,
    sortKey: String? = nil
) async throws -> Int64 {
    let fileName = URL(fileURLWithPath: path).lastPathComponent
    let resolvedSortKey = sortKey ?? path.lowercased()

    return try await database.pool.write { db in
        let arguments: StatementArguments = [
            imageID, path, folderID, fileName, size, mtime, isMissing, resolvedSortKey,
        ]
        try db.execute(sql: """
            INSERT INTO image_files
              (image_id, path, folder_id, file_name, size, mtime, is_missing, sort_key)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: arguments)
        return db.lastInsertedRowID
    }
}

func insertFolder(_ database: LibraryDatabase, path: String) async throws -> Int64 {
    let folder = try await database.addFolder(path: path)
    guard let id = folder.id else { throw TestSupportError.missingRowID }
    return id
}

func insertTag(_ database: LibraryDatabase, name: String) async throws -> Int64 {
    let tag = try await database.addTag(name: name)
    guard let id = tag.id else { throw TestSupportError.missingRowID }
    return id
}

func attachTag(_ database: LibraryDatabase, imageID: Int64, tagID: Int64) async throws {
    try await database.pool.write { db in
        try db.execute(
            sql: "INSERT INTO image_tags (image_id, tag_id) VALUES (?, ?)",
            arguments: [imageID, tagID]
        )
    }
}

func makeFolder(_ temporary: TemporaryLibrary, name: String) throws -> URL {
    let url = temporary.directory.appending(path: name, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

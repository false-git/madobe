import Foundation

/// スキャンで確定した1ファイル分の登録内容。
struct ScanFileInsert: Sendable, Equatable {
    let folderID: Int64
    let path: String
    let fileName: String
    let size: Int64
    let mtime: Double
    let sortKey: String
    let sha256: String
    let width: Int
    let height: Int
    let format: String
}

struct ScanInsertSummary: Sendable, Equatable {
    var insertedImages = 0
    var insertedFiles = 0
    var duplicateContents = 0
    var skippedExistingPaths = 0
}

import Foundation

/// スキャンで確定した1ファイル分の登録内容。
struct ScanFileInsert: Sendable, Equatable {
    let folderID: Int64
    let path: String
    let fileName: String
    let size: Int64
    let mtime: Double
    let sortKey: String
    let nameSortKey: String
    let sha256: String
    let width: Int
    let height: Int
    let format: String
    let mediaType: MediaType
    let durationMS: Int64?
    let metadata: ParsedMetadata?
    let metadataState: MetadataState
    let metadataParserVersion: Int
}

/// 既存の `image_files` 行。差分判定に使う。
struct ExistingFileRecord: Sendable, Equatable {
    let fileID: Int64
    let imageID: Int64
    let path: String
    let size: Int64
    let mtime: Double
    let isMissing: Bool
}

/// 1バッチ分の登録操作。
enum ScanFileAction: Sendable, Equatable {
    /// path + size + mtime が一致。ハッシュしない。
    case unchanged(fileID: Int64, folderID: Int64)
    /// 既存パスの内容またはメタデータが変わった。
    case updated(fileID: Int64, file: ScanFileInsert)
    /// 新規パス。
    case inserted(ScanFileInsert)
}

struct ScanApplySummary: Sendable, Equatable {
    var unchangedFiles = 0
    var updatedFiles = 0
    var relinkedFiles = 0
    var insertedImages = 0
    var insertedFiles = 0
    var duplicateContents = 0
    var insertedFileIDs: [Int64] = []
}

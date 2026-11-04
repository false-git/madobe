import Foundation

struct ScanProgress: Sendable, Equatable {
    enum Phase: String, Sendable {
        case enumerating
        case hashing
        case writing
        case missing
        case reconciling
        case finished
    }

    var phase: Phase
    var filesSeen = 0
    var filesHashed = 0
    var unchangedFiles = 0
    var updatedFiles = 0
    var relinkedFiles = 0
    var insertedImages = 0
    var insertedFiles = 0
    var duplicateContents = 0
    var missingFiles = 0
    var movedFiles = 0
    var errorCount = 0
    var currentPath: String?
}

struct ScanSummary: Sendable, Equatable {
    var filesSeen = 0
    var filesHashed = 0
    var unchangedFiles = 0
    var updatedFiles = 0
    var relinkedFiles = 0
    var insertedImages = 0
    var insertedFiles = 0
    var duplicateContents = 0
    var missingFiles = 0
    var movedFiles = 0
    var errorCount = 0
    var cancelled = false
    var missingSkippedForSafety = false
    var missingSkippedForIncompleteScan = false
    var enumerateDuration: Duration = .zero
    var hashWorkDuration: Duration = .zero
    var writeDuration: Duration = .zero
    var totalDuration: Duration = .zero

    /// この走査で新規追加したファイル行。フォルダ間移動の統合に使う。
    var newFileIDs: [Int64] = []
}

enum ScanCoordinatorEvent: Sendable {
    case progress(ScanProgress)
    case completed(ScanSummary)
}

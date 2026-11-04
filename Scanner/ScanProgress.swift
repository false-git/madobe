import Foundation

struct ScanProgress: Sendable, Equatable {
    enum Phase: String, Sendable {
        case enumerating
        case hashing
        case writing
        case finished
    }

    var phase: Phase
    var filesSeen = 0
    var filesHashed = 0
    var insertedImages = 0
    var insertedFiles = 0
    var duplicateContents = 0
    var skippedExistingPaths = 0
    var errorCount = 0
    var currentPath: String?
}

struct ScanSummary: Sendable, Equatable {
    var filesSeen = 0
    var filesHashed = 0
    var insertedImages = 0
    var insertedFiles = 0
    var duplicateContents = 0
    var skippedExistingPaths = 0
    var errorCount = 0
    var cancelled = false
    var enumerateDuration: Duration = .zero
    var hashWorkDuration: Duration = .zero
    var writeDuration: Duration = .zero
    var totalDuration: Duration = .zero
}

enum ScanCoordinatorEvent: Sendable {
    case progress(ScanProgress)
    case completed(ScanSummary)
}

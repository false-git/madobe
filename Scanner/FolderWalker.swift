import Foundation

struct ScannedFile: Sendable, Equatable {
    let url: URL
    let path: String
    let fileName: String
    let size: Int64
    let mtime: Double
    let sortKey: String

    var stat: FileStat {
        FileStat(size: size, mtime: mtime)
    }
}

struct FolderWalkSummary: Sendable, Equatable {
    let filesSeen: Int
    let errorCount: Int
    let completed: Bool
    let duration: Duration
}

enum FolderWalkEvent: Sendable {
    case file(ScannedFile)
    case completed(FolderWalkSummary)
}

enum FolderWalkerError: Error, LocalizedError, Sendable {
    case folderUnavailable(String)
    case notDirectory(String)
    case cannotEnumerate(String)

    var errorDescription: String? {
        switch self {
        case .folderUnavailable(let path):
            return "フォルダに到達できません: \(path)"
        case .notDirectory(let path):
            return "フォルダではありません: \(path)"
        case .cannotEnumerate(let path):
            return "フォルダを列挙できません: \(path)"
        }
    }
}

/// フォルダを再帰列挙し、対象画像をストリームで返す。
/// M2-2では `FileManager.enumerator`。M2-3で `getattrlistbulk` 版に置き換える。
struct FolderWalker: Sendable {
    func walk(folder: URL) -> AsyncThrowingStream<FolderWalkEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .utility) {
                let clock = ContinuousClock()
                let start = clock.now
                var filesSeen = 0
                var errorCount = 0

                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) else {
                    continuation.finish(throwing: FolderWalkerError.folderUnavailable(folder.path))
                    return
                }
                guard isDirectory.boolValue else {
                    continuation.finish(throwing: FolderWalkerError.notDirectory(folder.path))
                    return
                }

                let keys: [URLResourceKey] = [
                    .isRegularFileKey,
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .fileSizeKey,
                    .contentModificationDateKey,
                ]
                let keySet = Set(keys)

                guard let enumerator = FileManager.default.enumerator(
                    at: folder,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { _, _ in
                        errorCount += 1
                        return true
                    }
                ) else {
                    continuation.finish(throwing: FolderWalkerError.cannotEnumerate(folder.path))
                    return
                }

                while let url = enumerator.nextObject() as? URL {
                    if Task.isCancelled { break }

                    guard let values = try? url.resourceValues(forKeys: keySet) else {
                        errorCount += 1
                        continue
                    }

                    if values.isDirectory == true {
                        if values.isSymbolicLink == true {
                            enumerator.skipDescendants()
                        }
                        continue
                    }

                    guard values.isRegularFile == true else { continue }
                    guard !ScanRules.isHidden(url), ScanRules.isSupported(url) else { continue }

                    let path = PathNormalizer.filePath(url)
                    let file = ScannedFile(
                        url: url,
                        path: path,
                        fileName: url.lastPathComponent.precomposedStringWithCanonicalMapping,
                        size: Int64(values.fileSize ?? 0),
                        mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                        sortKey: SortKey.make(from: path)
                    )
                    filesSeen += 1
                    continuation.yield(.file(file))
                }

                continuation.yield(.completed(FolderWalkSummary(
                    filesSeen: filesSeen,
                    errorCount: errorCount,
                    completed: !Task.isCancelled,
                    duration: start.duration(to: clock.now)
                )))
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

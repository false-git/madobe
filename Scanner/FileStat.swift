import Foundation

struct FileStat: Sendable, Equatable {
    let size: Int64
    let mtime: Double

    static func read(at url: URL) throws -> FileStat {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
        ]
        let values = try url.resourceValues(forKeys: keys)
        guard values.isRegularFile == true else {
            throw FileStatError.notRegularFile(url.path)
        }
        return FileStat(
            size: Int64(values.fileSize ?? 0),
            mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0
        )
    }
}

enum FileStatError: Error, LocalizedError, Sendable {
    case notRegularFile(String)

    var errorDescription: String? {
        switch self {
        case .notRegularFile(let path):
            return "通常ファイルではありません: \(path)"
        }
    }
}

import Darwin
import Foundation

enum ScanSettings {
    static let localHashConcurrency = 8
    static let networkHashConcurrency = 2
    private static let minimumBatchSize = 16

    /// ローカルは8、ネットワークは2を既定にする。
    /// `MADOBE_SCAN_CONCURRENCY` で計測用に上書きできる。
    static func hashConcurrency(for folder: URL) -> Int {
        if let override = ProcessInfo.processInfo.environment["MADOBE_SCAN_CONCURRENCY"],
           let value = Int(override), value > 0 {
            return value
        }
        return isLocalVolume(folder) ? localHashConcurrency : networkHashConcurrency
    }

    static func batchSize(for concurrency: Int) -> Int {
        max(minimumBatchSize, concurrency * 4)
    }

    static var walkerStrategy: WalkStrategy {
        switch ProcessInfo.processInfo.environment["MADOBE_SCAN_WALKER"]?.lowercased() {
        case "bulk":
            return .bulk
        case "enumerator":
            return .enumerator
        default:
            return .automatic
        }
    }

    private static func isLocalVolume(_ folder: URL) -> Bool {
        var fileSystem = statfs()
        guard statfs(folder.path, &fileSystem) == 0 else {
            return true
        }
        return (fileSystem.f_flags & UInt32(MNT_LOCAL)) != 0
    }
}

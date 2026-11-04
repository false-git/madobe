import CryptoKit
import Foundation

/// パス + size + mtime から作るファイル指紋。
/// M1では内容ハッシュがまだ無いため、キャッシュの無効化判定に使う（M2で内容ハッシュへ移行）。
enum FileFingerprint {
    static func make(for url: URL) -> String? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isRegularFile == true else {
            return nil
        }

        let path = url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
        let size = values.fileSize ?? 0
        let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        let seed = "\(path)\u{1F}\(size)\u{1F}\(mtime)"

        return SHA256.hash(data: Data(seed.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

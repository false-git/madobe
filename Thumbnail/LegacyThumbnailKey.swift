import CryptoKit
import Foundation

/// M1のサムネイルキャッシュキー。M1と同じ入力から同じSHA-256を作る。
/// M2以降は内容ハッシュをキーにし、このキーは旧キャッシュの移行にだけ使う。
enum LegacyThumbnailKey {
    static func make(path: String, size: Int64, mtime: Double) -> String {
        let seed = "\(path)\u{1F}\(size)\u{1F}\(mtime)"
        return SHA256.hash(data: Data(seed.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

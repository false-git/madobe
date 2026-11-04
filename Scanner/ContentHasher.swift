import CryptoKit
import Foundation

struct ContentHash: Sendable, Equatable {
    let sha256: String
    let stat: FileStat
}

enum ContentHasherError: Error, LocalizedError, Sendable {
    case fileChanged

    var errorDescription: String? {
        switch self {
        case .fileChanged:
            return "ハッシュ計算中にファイルが変更されました"
        }
    }
}

/// ファイル内容のSHA-256をストリーミングで計算する。
/// 読み込みの前後でsize/mtimeを比べ、変化していれば結果を捨てる。
enum ContentHasher {
    private static let bufferSize = 1 << 20

    static func hash(url: URL) throws -> ContentHash {
        let before = try FileStat.read(at: url)

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: bufferSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }

        let after = try FileStat.read(at: url)
        guard before == after else {
            throw ContentHasherError.fileChanged
        }

        return ContentHash(sha256: digest(hasher.finalize()), stat: after)
    }

    static func sha256(of data: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: data)
        return digest(hasher.finalize())
    }

    private static func digest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

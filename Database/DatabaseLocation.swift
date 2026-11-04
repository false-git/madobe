import Foundation

/// ライブラリDBの配置。キャッシュとは分離し、ユーザーデータとして扱う。
enum DatabaseLocation {
    static let folderName = "Madobe"
    static let fileName = "library.sqlite"

    /// 通常は `~/Library/Application Support/Madobe`。
    /// 開発・ベンチマーク時のみ `MADOBE_DATA_ROOT` で分離できる。
    static var dataRootURL: URL {
        if let override = ProcessInfo.processInfo.environment["MADOBE_DATA_ROOT"],
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }

        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appending(path: folderName, directoryHint: .isDirectory)
    }

    static var databaseURL: URL {
        dataRootURL.appending(path: fileName, directoryHint: .notDirectory)
    }
}

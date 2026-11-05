import Foundation

/// サムネイルJPEGのディスクキャッシュ。
/// 新配置：`~/Library/Caches/Madobe/thumbs/v2/<sha先頭2文字>/<sha>_<長辺>.jpg`
/// 旧配置：`~/Library/Caches/Madobe/thumbs/<fingerprint先頭2文字>/<fingerprint>_<長辺>.jpg`
actor ThumbnailDiskCache {
    static let shared = ThumbnailDiskCache()

    private let legacyRootURL: URL
    private let rootURL: URL
    private let fileManager = FileManager.default

    init(cacheRootURL: URL = AppSettings.cacheRootURL) {
        legacyRootURL = cacheRootURL.appending(path: "thumbs", directoryHint: .isDirectory)
        rootURL = legacyRootURL.appending(path: "v2", directoryHint: .isDirectory)
    }

    nonisolated static func defaultRootURL() -> URL {
        AppSettings.cacheRootURL
            .appending(path: "thumbs", directoryHint: .isDirectory)
            .appending(path: "v2", directoryHint: .isDirectory)
    }

    func data(for sha256: String, size: ThumbnailSize) -> Data? {
        try? Data(
            contentsOf: fileURL(sha256: sha256, size: size),
            options: .mappedIfSafe
        )
    }

    func store(_ data: Data, sha256: String, size: ThumbnailSize) {
        let url = fileURL(sha256: sha256, size: size)
        do {
            try fileManager.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            // キャッシュ書き込みは best-effort。失敗しても表示は続行する。
        }
    }

    /// 指定sha256のサムネイルを全サイズ削除する。空になった先頭2文字ディレクトリも消す。
    func remove(sha256: String) {
        for size in ThumbnailSize.allCases {
            try? fileManager.removeItem(at: fileURL(sha256: sha256, size: size))
        }

        let directory = rootURL.appending(
            path: String(sha256.prefix(2)),
            directoryHint: .isDirectory
        )
        if let contents = try? fileManager.contentsOfDirectory(atPath: directory.path),
           contents.isEmpty {
            try? fileManager.removeItem(at: directory)
        }
    }

    /// M1の旧キーからv2へ移動する。v2に既にあれば旧ファイルだけ消す。
    func migrateLegacy(legacyKey: String, sha256: String, size: ThumbnailSize) {        let source = legacyFileURL(fingerprint: legacyKey, size: size)
        guard fileManager.fileExists(atPath: source.path) else { return }

        let destination = fileURL(sha256: sha256, size: size)
        if fileManager.fileExists(atPath: destination.path) {
            try? fileManager.removeItem(at: source)
            return
        }

        do {
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            // 移行できなければ次回の生成に任せる。
        }
    }

    /// 全登録フォルダの初回スキャン後に呼ぶ。旧配置だけを削除し、v2は残す。
    func removeLegacyCacheIfNeeded() {
        let version = UserDefaults.standard.integer(forKey: AppSettings.thumbnailCacheLayoutKey)
        guard version < AppSettings.thumbnailCacheLayoutVersion else { return }

        if let entries = try? fileManager.contentsOfDirectory(
            at: legacyRootURL,
            includingPropertiesForKeys: nil
        ) {
            for entry in entries where entry.lastPathComponent != "v2" {
                try? fileManager.removeItem(at: entry)
            }
        }

        UserDefaults.standard.set(
            AppSettings.thumbnailCacheLayoutVersion,
            forKey: AppSettings.thumbnailCacheLayoutKey
        )
    }

    private func fileURL(sha256: String, size: ThumbnailSize) -> URL {
        rootURL
            .appending(path: String(sha256.prefix(2)), directoryHint: .isDirectory)
            .appending(path: "\(sha256)_\(size.longEdge).jpg", directoryHint: .notDirectory)
    }

    private func legacyFileURL(fingerprint: String, size: ThumbnailSize) -> URL {
        legacyRootURL
            .appending(path: String(fingerprint.prefix(2)), directoryHint: .isDirectory)
            .appending(path: "\(fingerprint)_\(size.longEdge).jpg", directoryHint: .notDirectory)
    }
}

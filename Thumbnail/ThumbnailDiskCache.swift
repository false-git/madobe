import Foundation

/// サムネイルJPEGのディスクキャッシュ。
/// 配置：`~/Library/Caches/Madobe/thumbs/<fingerprint先頭2文字>/<fingerprint>_<長辺>.jpg`
actor ThumbnailDiskCache {
    static let shared = ThumbnailDiskCache()

    private let rootURL: URL
    private let fileManager = FileManager.default

    init() {
        rootURL = Self.defaultRootURL()
    }

    nonisolated static func defaultRootURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches
            .appending(path: AppSettings.cacheFolderName, directoryHint: .isDirectory)
            .appending(path: "thumbs", directoryHint: .isDirectory)
    }

    func data(for fingerprint: String, size: ThumbnailSize) -> Data? {
        try? Data(contentsOf: fileURL(fingerprint: fingerprint, size: size), options: .mappedIfSafe)
    }

    func store(_ data: Data, fingerprint: String, size: ThumbnailSize) {
        let url = fileURL(fingerprint: fingerprint, size: size)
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

    private func fileURL(fingerprint: String, size: ThumbnailSize) -> URL {
        rootURL
            .appending(path: String(fingerprint.prefix(2)), directoryHint: .isDirectory)
            .appending(path: "\(fingerprint)_\(size.longEdge).jpg", directoryHint: .notDirectory)
    }
}

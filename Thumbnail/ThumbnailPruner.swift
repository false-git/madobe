import Foundation

/// ディスクキャッシュの上限管理（SPEC §8.1）。最終利用日時の古いものから削除する。
actor ThumbnailPruner {
    static let shared = ThumbnailPruner()

    private var writesSincePrune = 0
    private var lastPrune = Date.distantPast

    /// サムネイルを書き込むたびに呼ぶ。一定回数ごとに、かつ60秒に1回まで実行する。
    func noteWrite() {
        writesSincePrune += 1
        guard writesSincePrune >= 100 else { return }
        writesSincePrune = 0

        guard Date().timeIntervalSince(lastPrune) >= 60 else { return }
        Task { pruneIfNeeded() }
    }

    func pruneIfNeeded() {
        let now = Date()
        guard now.timeIntervalSince(lastPrune) >= 60 else { return }
        lastPrune = now

        let rootURL = ThumbnailDiskCache.defaultRootURL()
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]

        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Array(keys)
        ) else {
            return
        }

        var totalBytes: Int64 = 0
        var entries: [(url: URL, size: Int64, date: Date)] = []

        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else {
                continue
            }
            let size = Int64(values.fileSize ?? 0)
            totalBytes += size
            entries.append((url, size, values.contentModificationDate ?? .distantPast))
        }

        guard totalBytes > AppSettings.thumbnailCacheLimitBytes else { return }

        for entry in entries.sorted(by: { $0.date < $1.date }) {
            guard totalBytes > AppSettings.thumbnailCacheLimitBytes else { break }
            if (try? fileManager.removeItem(at: entry.url)) != nil {
                totalBytes -= entry.size
            }
        }
    }
}

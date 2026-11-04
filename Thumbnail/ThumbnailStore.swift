import Foundation

/// サムネイル取得の窓口。メモリキャッシュ → ディスクキャッシュ → 生成、の順で解決する。
///
/// M1では内容ハッシュがまだ無いため、キャッシュキーは
/// 「正規化パス + size + mtime」のSHA-256で代用する（M2で内容ハッシュへ移行）。
final class ThumbnailStore: @unchecked Sendable {
    static let shared = ThumbnailStore()

    private let memory: NSCache<NSString, NSData>

    private init() {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = AppSettings.thumbnailMemoryCacheLimitBytes
        cache.countLimit = 2_000
        memory = cache
    }

    func thumbnailData(for url: URL, size: ThumbnailSize) async -> Data? {
        guard let fingerprint = FileFingerprint.make(for: url) else { return nil }
        let memoryKey = "\(fingerprint)_\(size.longEdge)" as NSString

        if let cached = memory.object(forKey: memoryKey) {
            return cached as Data
        }

        if let diskData = await ThumbnailDiskCache.shared.data(for: fingerprint, size: size) {
            memory.setObject(diskData as NSData, forKey: memoryKey, cost: diskData.count)
            return diskData
        }

        let generated = await Task.detached(priority: .userInitiated) {
            ThumbnailGenerator.generateJPEG(for: url, longEdge: size.longEdge)
        }.value

        guard let data = generated else { return nil }

        memory.setObject(data as NSData, forKey: memoryKey, cost: data.count)
        await ThumbnailDiskCache.shared.store(data, fingerprint: fingerprint, size: size)
        await ThumbnailPruner.shared.noteWrite()
        return data
    }
}

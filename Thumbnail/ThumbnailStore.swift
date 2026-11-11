import Foundation

/// サムネイル取得の窓口。メモリキャッシュ → v2ディスクキャッシュ → 旧キー移行 → 生成、の順で解決する。
final class ThumbnailStore: @unchecked Sendable {
    static let shared = ThumbnailStore()

    private let memory: NSCache<NSString, NSData>
    private let disk: ThumbnailDiskCache

    init(disk: ThumbnailDiskCache = .shared) {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = AppSettings.thumbnailMemoryCacheLimitBytes
        cache.countLimit = 2_000
        self.memory = cache
        self.disk = disk
    }

    func thumbnailData(
        identity: String,
        sourceURL: URL?,
        sourcePath: String?,
        sourceSize: Int64?,
        sourceMTime: Double?,
        durationMS: Int64?,
        mediaType: MediaType,
        size: ThumbnailSize,
        isSourceAvailable: Bool
    ) async -> Data? {
        let memoryKey = "\(identity)_\(size.longEdge)" as NSString

        if let cached = memory.object(forKey: memoryKey) {
            return cached as Data
        }

        if let diskData = await disk.data(for: identity, size: size) {
            memory.setObject(diskData as NSData, forKey: memoryKey, cost: diskData.count)
            return diskData
        }

        if mediaType == .image,
           let sourcePath,
           let sourceSize,
           let sourceMTime {
            let legacyKey = LegacyThumbnailKey.make(
                path: sourcePath,
                size: sourceSize,
                mtime: sourceMTime
            )
            await disk.migrateLegacy(legacyKey: legacyKey, sha256: identity, size: size)

            if let migrated = await disk.data(for: identity, size: size) {
                memory.setObject(migrated as NSData, forKey: memoryKey, cost: migrated.count)
                return migrated
            }
        }

        guard isSourceAvailable, let sourceURL else {
            return nil
        }

        let generated: Data?
        switch mediaType {
        case .image:
            generated = await Task.detached(priority: .userInitiated) {
                ThumbnailGenerator.generateJPEG(for: sourceURL, longEdge: size.longEdge)
            }.value
        case .video:
            generated = await Task.detached(priority: .utility) {
                await VideoPosterGenerator.generateJPEG(
                    for: sourceURL,
                    longEdge: size.longEdge,
                    durationMS: durationMS
                )
            }.value
        }

        guard let data = generated else { return nil }

        memory.setObject(data as NSData, forKey: memoryKey, cost: data.count)
        await disk.store(data, sha256: identity, size: size)
        await ThumbnailPruner.shared.noteWrite()
        return data
    }

    /// パージされた画像のメモリ・ディスクキャッシュを全サイズ削除する。
    func remove(sha256: String) async {
        for size in ThumbnailSize.allCases {
            memory.removeObject(forKey: "\(sha256)_\(size.longEdge)" as NSString)
        }
        await disk.remove(sha256: sha256)
    }
}

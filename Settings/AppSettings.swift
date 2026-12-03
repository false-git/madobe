import CoreGraphics
import Foundation

enum AppSettings {
    static let cacheFolderName = "Madobe"

    /// 通常は `~/Library/Caches/Madobe`。
    /// ベンチマーク時のみ `MADOBE_CACHE_ROOT` でキャッシュ先を分離できる。
    static var cacheRootURL: URL {
        if let override = ProcessInfo.processInfo.environment["MADOBE_CACHE_ROOT"],
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appending(path: cacheFolderName, directoryHint: .isDirectory)
    }

    /// SPEC §8.1: サムネイルディスクキャッシュの上限（既定2GB）
    static let thumbnailCacheLimitBytes: Int64 = 2 * 1024 * 1024 * 1024
    /// サムネイルJPEGのメモリキャッシュ上限（表示用デコードの512MBとは別枠）
    static let thumbnailMemoryCacheLimitBytes = 128 * 1024 * 1024
    /// サムネイルのディスク配置バージョン。M1は1、M2以降は2（内容ハッシュ＋v2）。
    static let thumbnailCacheLayoutKey = "thumbnailCacheLayoutVersion"
    static let thumbnailCacheLayoutVersion = 2

    /// SPEC §8.2: 表示用デコード画像のメモリキャッシュ上限。
    /// この1箇所を192に変えると192MiBへ切り替わる（M9-1の調整用）。
    static let imageMemoryCacheLimitMiB = 256
    static let imageMemoryCacheLimitBytes = imageMemoryCacheLimitMiB * 1024 * 1024
    /// SPEC §8.2: キャッシュに保持する画像枚数の上限。
    static let imageMemoryCacheCountLimit = 96
    /// SPEC §8.2: 先読み枚数（既定：前方3・後方2）。UserDefaultsで調整可能。
    static var prefetchForwardCount: Int {
        let value = UserDefaults.standard.integer(forKey: "prefetchForwardCount")
        return value > 0 ? value : 3
    }

    static var prefetchBackwardCount: Int {
        let value = UserDefaults.standard.integer(forKey: "prefetchBackwardCount")
        return value > 0 ? value : 2
    }

    static let viewerResizeQuantumPoints: Double = 64

    static let minGridCellWidth: Double = 96
    static let maxGridCellWidth: Double = 256
    static let defaultGridCellWidth: Double = 160
    static let gridCellWidthStep: Double = 24
    static let gridCellWidthKey = "gridCellWidth"

    /// グリッドのトラックパッドスクロール倍率。
    static let gridScrollMultiplierKey = "gridScrollMultiplier"
    static let defaultGridScrollMultiplier: Double = 1.5
    static let minGridScrollMultiplier: Double = 1.0
    static let maxGridScrollMultiplier: Double = 4.0

    static func clampGridScrollMultiplier(_ value: Double) -> Double {
        min(max(value, minGridScrollMultiplier), maxGridScrollMultiplier)
    }

    /// ライブラリ全体の並び順。
    static let librarySortOrderKey = "librarySortOrder"
    /// コレクションごとの並び順（キーはコレクションIDの文字列）。
    static let collectionSortOrdersKey = "collectionSortOrders"

    /// 追加先（ターゲット）コレクションのID。未設定はキーなし。
    static let targetCollectionIDKey = "targetCollectionID"

    /// サイドバーのフォルダグループのうち、折りたたみ中のもの。
    /// 保存するのは閉じているグループのID（親ディレクトリの絶対パス）だけ。
    static let folderSidebarCollapsedGroupsKey = "folderSidebarCollapsedGroups"

    /// スライドショーの既定値。
    static let slideshowIntervalSecondsKey = "slideshowIntervalSeconds"
    static let slideshowEndBehaviorKey = "slideshowEndBehavior"
    static let slideshowShuffleKey = "slideshowShuffle"
}

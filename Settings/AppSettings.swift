import CoreGraphics
import Foundation

enum AppSettings {
    static let cacheFolderName = "Madobe"

    /// SPEC §8.1: サムネイルディスクキャッシュの上限（既定2GB）
    static let thumbnailCacheLimitBytes: Int64 = 2 * 1024 * 1024 * 1024
    /// サムネイルJPEGのメモリキャッシュ上限（表示用デコードの512MBとは別枠）
    static let thumbnailMemoryCacheLimitBytes = 128 * 1024 * 1024

    /// SPEC §8.2: 表示用デコード画像のメモリキャッシュ上限（既定512MB）
    static let imageMemoryCacheLimitBytes = 512 * 1024 * 1024
    /// SPEC §8.2: 先読み枚数（既定：前方3・後方2）
    static let prefetchForwardCount = 3
    static let prefetchBackwardCount = 2

    static let viewerResizeQuantumPoints: Double = 64

    static let minGridCellWidth: Double = 96
    static let maxGridCellWidth: Double = 256
    static let defaultGridCellWidth: Double = 160
    static let gridCellWidthStep: Double = 24
    static let gridCellWidthKey = "gridCellWidth"
}

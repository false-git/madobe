import CoreGraphics
import Foundation

enum AppSettings {
    static let cacheFolderName = "Madobe"

    /// SPEC §8.1: サムネイルディスクキャッシュの上限（既定2GB）
    static let thumbnailCacheLimitBytes: Int64 = 2 * 1024 * 1024 * 1024
    /// サムネイルJPEGのメモリキャッシュ上限（表示用デコードの512MBとは別枠）
    static let thumbnailMemoryCacheLimitBytes = 128 * 1024 * 1024

    static let minGridCellWidth: Double = 96
    static let maxGridCellWidth: Double = 256
    static let defaultGridCellWidth: Double = 160
    static let gridCellWidthStep: Double = 24
    static let gridCellWidthKey = "gridCellWidth"
}

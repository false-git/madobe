import Foundation

/// 走査対象の規則。M1のフォルダ直読みとM2のスキャナで共有する。
enum ScanRules {
    static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "gif", "mp4",
    ]

    static let videoExtensions: Set<String> = ["mp4"]

    /// Finderのパッケージ判定を全再現はできないため、画像ライブラリで遭遇しうる拡張子だけ扱う。
    static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "pkg",
        "xcodeproj", "xcworkspace", "playground",
    ]

    static func isSupported(_ url: URL) -> Bool {
        isSupportedFileName(url.lastPathComponent)
    }

    static func isSupportedFileName(_ name: String) -> Bool {
        supportedExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func isVideo(_ url: URL) -> Bool {
        isVideoFileName(url.lastPathComponent)
    }

    static func isVideoFileName(_ name: String) -> Bool {
        videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func isHidden(_ url: URL) -> Bool {
        isHiddenName(url.lastPathComponent)
    }

    static func isHiddenName(_ name: String) -> Bool {
        name.hasPrefix(".")
    }

    static func isPackageDirectory(_ name: String) -> Bool {
        packageExtensions.contains((name as NSString).pathExtension.lowercased())
    }
}

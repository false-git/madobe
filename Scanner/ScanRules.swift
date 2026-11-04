import Foundation

/// 走査対象の規則。M1のフォルダ直読みとM2のスキャナで共有する。
enum ScanRules {
    static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "gif",
    ]

    static func isSupported(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    static func isHidden(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix(".")
    }
}

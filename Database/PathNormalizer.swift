import Foundation

/// パスの正規化。SPEC §6.2 に従い、比較・保存はNFCで行う。
enum PathNormalizer {
    /// 登録フォルダのルート。シンボリックリンクを解決して重複登録を防ぐ。
    static func folderPath(_ url: URL) -> String {
        url.standardizedFileURL
            .resolvingSymlinksInPath()
            .path
            .precomposedStringWithCanonicalMapping
    }

    /// ファイルのパス。標準化とNFCのみ行い、シンボリックリンクは解決しない。
    static func filePath(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
    }

    static func path(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping
    }

    static func tagName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
    }

    static func collectionName(_ name: String) -> String {
        tagName(name)
    }
}

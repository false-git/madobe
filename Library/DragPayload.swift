import Foundation

/// グリッドからコレクションへのドラッグに使うペイロード。
/// 独自UTIを増やさず、接頭辞付きのテキストとして運ぶ。
enum DragPayload {
    static let prefix = "madobe-image-ids:"

    static func string(for imageIDs: [Int64]) -> String {
        guard let data = try? JSONEncoder().encode(imageIDs),
              let json = String(data: data, encoding: .utf8) else {
            return prefix + "[]"
        }
        return prefix + json
    }

    static func imageIDs(from string: String) -> [Int64]? {
        guard string.hasPrefix(prefix) else { return nil }
        let json = String(string.dropFirst(prefix.count))
        guard let data = json.data(using: .utf8),
              let ids = try? JSONDecoder().decode([Int64].self, from: data) else {
            return nil
        }
        return ids
    }
}

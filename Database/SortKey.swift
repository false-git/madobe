import Foundation

/// 表示用の自然順キー。SQLの `ORDER BY` で `img2` が `img10` より前に来るようにする。
enum SortKey {
    private static let digitWidth = 12

    static func make(from path: String) -> String {
        naturalKey(PathNormalizer.path(path).lowercased())
    }

    /// ファイル名だけの自然順キー。複数フォルダをまたぐ並びに使う。
    static func make(fromName name: String) -> String {
        naturalKey(PathNormalizer.path(name).lowercased())
    }

    private static func naturalKey(_ normalized: String) -> String {
        var result = ""
        var digits = ""

        func flushDigits() {
            guard !digits.isEmpty else { return }
            if digits.count < digitWidth {
                result += String(repeating: "0", count: digitWidth - digits.count)
            }
            result += digits
            digits = ""
        }

        for character in normalized {
            if character.isNumber {
                digits.append(character)
            } else {
                flushDigits()
                result.append(character)
            }
        }
        flushDigits()
        return result
    }
}

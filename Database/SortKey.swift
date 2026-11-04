import Foundation

/// 表示用の自然順キー。SQLの `ORDER BY` で `img2` が `img10` より前に来るようにする。
enum SortKey {
    private static let digitWidth = 12

    static func make(from path: String) -> String {
        let normalized = PathNormalizer.path(path).lowercased()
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

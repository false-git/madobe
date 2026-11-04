import Foundation

/// ユーザー入力をFTS5のMATCH式へ安全に変換する。
/// 生の入力をそのまま渡さない。
enum FTSQueryBuilder {
    private static let maximumInputLength = 200
    private static let maximumTokenCount = 8

    static func make(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let parts = split(String(trimmed.prefix(maximumInputLength)))
        var tokens: [String] = []

        for part in parts {
            guard tokens.count < maximumTokenCount else { break }
            let value = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, containsSearchableCharacter(value) else { continue }

            let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            if part.isPhrase {
                tokens.append("\"\(escaped)\"")
            } else {
                tokens.append("\"\(escaped)\"*")
            }
        }

        guard !tokens.isEmpty else { return nil }
        return tokens.joined(separator: " AND ")
    }

    private struct Part {
        let text: String
        let isPhrase: Bool
    }

    private static func split(_ input: String) -> [Part] {
        var parts: [Part] = []
        var current = ""
        var inQuotes = false

        for character in input {
            if character == "\"" {
                if inQuotes {
                    parts.append(Part(text: current, isPhrase: true))
                    current = ""
                    inQuotes = false
                } else {
                    appendWord(&parts, current)
                    current = ""
                    inQuotes = true
                }
                continue
            }

            if character.isWhitespace && !inQuotes {
                appendWord(&parts, current)
                current = ""
            } else {
                current.append(character)
            }
        }

        if inQuotes {
            // 閉じていない引用符は通常の語として扱う。
            appendWord(&parts, current)
        } else {
            appendWord(&parts, current)
        }
        return parts
    }

    private static func appendWord(_ parts: inout [Part], _ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        parts.append(Part(text: trimmed, isPhrase: false))
    }

    private static func containsSearchableCharacter(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            CharacterSet.alphanumerics.contains(scalar)
        }
    }
}

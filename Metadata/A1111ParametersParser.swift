import Foundation

/// Forge / A1111 の `parameters` テキストを解釈する。
/// 解釈できなくても例外にせず、`rawParameters` だけを残す。
enum A1111ParametersParser {
    private static let knownKeys: Set<String> = [
        "steps",
        "sampler",
        "schedule type",
        "cfg scale",
        "seed",
        "size",
        "model hash",
        "model",
        "lora hashes",
        "vae",
        "clip skip",
        "denoising strength",
        "hires upscale",
        "hires steps",
        "hires upscaler",
        "tiling",
        "version",
    ]

    private static let parameterKeyPrefixes = [
        "steps:",
        "sampler:",
        "cfg scale:",
        "seed:",
        "model:",
        "lora hashes:",
        "size:",
        "schedule type:",
        "model hash:",
        "vae:",
        "clip skip:",
        "denoising strength:",
        "version:",
        "hires upscale:",
        "hires steps:",
        "hires upscaler:",
        "tiling:",
    ]

    private static let loraPattern = try! NSRegularExpression(
        pattern: #"<lora:([^:>]+)(?::([^>]+))?>"#,
        options: [.caseInsensitive]
    )

    static func parse(_ raw: String) -> ParsedMetadata {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        guard let parametersStart = findParametersStart(in: lines) else {
            return ParsedMetadata(rawParameters: raw)
        }

        let promptBlock = Array(lines[0..<parametersStart])
        let (prompt, negativePrompt) = splitPromptAndNegative(promptBlock)

        let parameterLines = Array(lines[parametersStart...])
        let parameterText = joinParameterLines(parameterLines)
        let fields = parseFields(parameterText)

        var loras = extractLoraNotations(from: prompt)
        mergeLoraHashes(fields["lora hashes"], into: &loras)

        return ParsedMetadata(
            prompt: prompt,
            negativePrompt: negativePrompt,
            seed: parseSeed(fields["seed"]),
            model: normalizedValue(fields["model"]),
            sampler: normalizedValue(fields["sampler"]),
            steps: parseSteps(fields["steps"]),
            cfgScale: parseCFG(fields["cfg scale"]),
            loras: loras,
            rawParameters: raw
        )
    }

    // MARK: - Parameter block detection

    private static func findParametersStart(in lines: [String]) -> Int? {
        for index in lines.indices.reversed() {
            if isParameterLine(lines[index]) {
                return index
            }
        }
        return nil
    }

    private static func isParameterLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let lowercased = trimmed.lowercased()

        if parameterKeyPrefixes.contains(where: { lowercased.hasPrefix($0) }) {
            return true
        }

        let keyCount = parameterKeyPrefixes.reduce(into: 0) { count, prefix in
            let key = String(prefix.dropLast())
            if lowercased.contains(key + ":") {
                count += 1
            }
        }
        return keyCount >= 2
    }

    private static func joinParameterLines(_ lines: [String]) -> String {
        guard let first = lines.first else { return "" }
        var result = first
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            if isKeyValueContinuation(trimmed) {
                result += ", " + trimmed
            } else {
                result += " " + trimmed
            }
        }
        return result
    }

    private static func isKeyValueContinuation(_ line: String) -> Bool {
        guard let colon = line.firstIndex(of: ":") else { return false }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, key.count <= 40 else { return false }
        return key.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" }
    }

    // MARK: - Prompt / negative

    private static func splitPromptAndNegative(_ lines: [String]) -> (String?, String?) {
        let marker = "negative prompt:"
        var negativeIndex: Int?

        for index in lines.indices.reversed() {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix(marker) {
                negativeIndex = index
                break
            }
        }

        guard let negativeIndex else {
            return (trimmedPrompt(lines), nil)
        }

        let promptLines = Array(lines[0..<negativeIndex])
        let negativeFirstLine = lines[negativeIndex].trimmingCharacters(in: .whitespaces)
        let negativeText = String(negativeFirstLine.dropFirst(marker.count))
        var negativeLines = [negativeText]
        negativeLines.append(contentsOf: lines[(negativeIndex + 1)...])

        return (
            trimmedPrompt(promptLines),
            trimmedPrompt(negativeLines)
        )
    }

    private static func trimmedPrompt(_ lines: [String]) -> String? {
        let text = lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: - Key / value fields

    private static func parseFields(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var lastKey: String?

        for component in splitComponents(text) {
            let trimmed = component.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            guard let colon = trimmed.firstIndex(of: ":") else {
                if let lastKey, !trimmed.isEmpty {
                    result[lastKey, default: ""] += ", " + trimmed
                }
                continue
            }

            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }

            let normalizedKey = key.lowercased()
            guard knownKeys.contains(normalizedKey) else {
                // 未知のキーはrawにだけ残す。値の続きとして連結しない。
                continue
            }

            result[normalizedKey] = unquote(value)
            lastKey = normalizedKey
        }

        return result
    }

    private static func splitComponents(_ text: String) -> [String] {
        var components: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false

        for character in text {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }

            if character == "\\" && inQuotes {
                current.append(character)
                escaped = true
                continue
            }

            if character == "\"" {
                inQuotes.toggle()
                current.append(character)
                continue
            }

            if character == "," && !inQuotes {
                components.append(current)
                current = ""
                continue
            }

            current.append(character)
        }

        components.append(current)
        return components
    }

    private static func unquote(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespaces)
        if result.count >= 2, result.first == "\"", result.last == "\"" {
            result.removeFirst()
            result.removeLast()
            result = result
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return result
    }

    private static func normalizedValue(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseSteps(_ value: String?) -> Int? {
        guard let value, let steps = Int(value.trimmingCharacters(in: .whitespaces)),
              steps > 0 else {
            return nil
        }
        return steps
    }

    private static func parseSeed(_ value: String?) -> Int64? {
        guard let value else { return nil }
        return Int64(value.trimmingCharacters(in: .whitespaces))
    }

    private static func parseCFG(_ value: String?) -> Double? {
        guard let value else { return nil }
        return Double(value.trimmingCharacters(in: .whitespaces))
    }

    // MARK: - LoRA

    private static func extractLoraNotations(from prompt: String?) -> [LoraEntry] {
        guard let prompt, !prompt.isEmpty else { return [] }

        let range = NSRange(prompt.startIndex..<prompt.endIndex, in: prompt)
        let matches = loraPattern.matches(in: prompt, options: [], range: range)
        var entries: [LoraEntry] = []

        for match in matches {
            guard let nameRange = Range(match.range(at: 1), in: prompt) else { continue }
            let name = normalizedLoraName(String(prompt[nameRange]))
            guard !name.isEmpty else { continue }
            guard !entries.contains(where: { sameLoraName($0.name, name) }) else {
                continue
            }

            var weight: Double?
            if match.range(at: 2).location != NSNotFound,
               let weightRange = Range(match.range(at: 2), in: prompt) {
                weight = Double(
                    String(prompt[weightRange]).trimmingCharacters(in: .whitespaces)
                )
            }

            entries.append(LoraEntry(name: name, weight: weight))
        }

        return entries
    }

    private static func mergeLoraHashes(_ value: String?, into entries: inout [LoraEntry]) {
        guard let value else { return }

        for part in value.split(separator: ",", omittingEmptySubsequences: true) {
            let item = String(part).trimmingCharacters(in: .whitespaces)
            guard let colon = item.range(of: ":", options: .backwards) else { continue }

            let name = normalizedLoraName(
                String(item[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
            )
            let hash = String(item[colon.upperBound...])
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard !name.isEmpty else { continue }

            if let index = entries.firstIndex(where: { sameLoraName($0.name, name) }) {
                if entries[index].hash == nil, !hash.isEmpty {
                    entries[index].hash = hash
                }
            } else {
                entries.append(LoraEntry(
                    name: name,
                    hash: hash.isEmpty ? nil : hash
                ))
            }
        }
    }

    private static func normalizedLoraName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
    }

    private static func sameLoraName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}

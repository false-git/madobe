import Foundation

/// Forge / A1111 の `parameters` から取り出した生成メタデータ。
/// パースに失敗した場合も `rawParameters` だけは必ず保持する。
struct ParsedMetadata: Equatable, Sendable {
    var prompt: String?
    var negativePrompt: String?
    var seed: Int64?
    var model: String?
    var sampler: String?
    var steps: Int?
    var cfgScale: Double?
    var loras: [LoraEntry]
    var rawParameters: String

    init(
        prompt: String? = nil,
        negativePrompt: String? = nil,
        seed: Int64? = nil,
        model: String? = nil,
        sampler: String? = nil,
        steps: Int? = nil,
        cfgScale: Double? = nil,
        loras: [LoraEntry] = [],
        rawParameters: String
    ) {
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.seed = seed
        self.model = model
        self.sampler = sampler
        self.steps = steps
        self.cfgScale = cfgScale
        self.loras = loras
        self.rawParameters = rawParameters
    }
}

struct LoraEntry: Codable, Equatable, Sendable {
    var name: String
    var weight: Double?
    var hash: String?

    init(name: String, weight: Double? = nil, hash: String? = nil) {
        self.name = name
        self.weight = weight
        self.hash = hash
    }
}

/// `images.metadata_state` と対応する。
enum MetadataState: Int, CaseIterable, Hashable, Sendable {
    case pending = 0
    case parsed = 1
    case none = 2
    case failed = 3

    var isProcessed: Bool { self != .pending }
}

enum LoraCoding {
    static func encode(_ entries: [LoraEntry]) -> String {
        guard !entries.isEmpty else { return "[]" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }

    static func decode(_ text: String?) -> [LoraEntry] {
        guard let text,
              let data = text.data(using: .utf8),
              let entries = try? JSONDecoder().decode([LoraEntry].self, from: data) else {
            return []
        }
        return entries
    }
}

/// メタデータ抽出の互換性管理用。パーサの挙動を変えたら上げる。
enum MetadataParserVersion {
    static let current = 2
}

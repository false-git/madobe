import Foundation

/// インスペクタ・ビューア向けに遅延取得する生成メタデータ。
struct ImageMetadataRecord: Equatable, Sendable {
    let imageID: Int64
    let prompt: String?
    let negativePrompt: String?
    let seed: Int64?
    let model: String?
    let sampler: String?
    let steps: Int?
    let cfgScale: Double?
    let loras: [LoraEntry]
    let rawParameters: String?
    let state: MetadataState
    let parserVersion: Int

    var hasParameters: Bool {
        state == .parsed
    }

    var hasLoRA: Bool {
        !loras.isEmpty
    }
}

/// バックフィル対象の画像1件。同じ画像が複数ファイルを持つ場合は複数行になる。
struct MetadataCandidate: Equatable, Sendable {
    let imageID: Int64
    let format: String
    let path: String
    let folderID: Int64?
    let parserVersion: Int
}

/// バックフィルで1画像分を更新する内容。
struct MetadataUpdate: Equatable, Sendable {
    let imageID: Int64
    let metadata: ParsedMetadata?
    let state: MetadataState

    init(imageID: Int64, metadata: ParsedMetadata?, state: MetadataState) {
        self.imageID = imageID
        self.metadata = metadata
        self.state = state
    }

    var lorasJSON: String? {
        guard state == .parsed, let metadata else { return nil }
        return LoraCoding.encode(metadata.loras)
    }
}

struct MetadataBackfillStats: Equatable, Sendable {
    var processed = 0
    var updated = 0
    var skipped = 0
}

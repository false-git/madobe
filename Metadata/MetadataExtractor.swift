import Foundation

/// PNGのテキストチャンクから生成メタデータを取り出す共通入口。
/// 走査とバックフィルの両方から使い、判定の重複を避ける。
enum MetadataExtractor {
    static func extract(
        from chunks: PNGTextChunks
    ) -> (metadata: ParsedMetadata?, state: MetadataState) {
        if let parameters = chunks.parameters, !parameters.isEmpty {
            return (A1111ParametersParser.parse(parameters), .parsed)
        }

        if let prompt = chunks.prompt, !prompt.isEmpty {
            return (ComfyWorkflowParser.parse(prompt), .parsed)
        }

        return (nil, .none)
    }
}

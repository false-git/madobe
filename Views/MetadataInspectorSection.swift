import SwiftUI

struct MetadataInspectorSection: View {
    let metadata: ImageMetadataRecord?
    let isLoading: Bool

    @State private var showsRawParameters = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("生成メタデータ")
                .font(.caption)
                .foregroundStyle(.secondary)

            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else if let metadata {
                content(for: metadata)
            } else {
                Text("生成メタデータはありません")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func content(for metadata: ImageMetadataRecord) -> some View {
        switch metadata.state {
        case .pending:
            Text("メタデータを解析中…")
                .font(.caption)
                .foregroundStyle(.secondary)

        case .none:
            Text("生成メタデータはありません")
                .font(.caption)
                .foregroundStyle(.secondary)

        case .failed:
            Text("生成メタデータを読み取れませんでした")
                .font(.caption)
                .foregroundStyle(.orange)

        case .parsed:
            if let prompt = metadata.prompt {
                metadataText(title: "プロンプト", value: prompt)
            }

            if let negative = metadata.negativePrompt {
                metadataText(title: "Negative prompt", value: negative)
            }

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                if let seed = metadata.seed {
                    detailRow("Seed", "\(seed)")
                }
                if let model = metadata.model {
                    detailRow("モデル", model)
                }
                if let sampler = metadata.sampler {
                    detailRow("サンプラー", sampler)
                }
                if let steps = metadata.steps {
                    detailRow("Steps", "\(steps)")
                }
                if let cfg = metadata.cfgScale {
                    detailRow("CFG scale", cfg.formatted(.number.precision(.fractionLength(0...2))))
                }
            }

            if !metadata.loras.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("LoRA")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(Array(metadata.loras.enumerated()), id: \.offset) { _, lora in
                        HStack(spacing: 4) {
                            Text(lora.name)
                                .font(.caption)
                            if let weight = lora.weight {
                                Text("@ \(weight.formatted(.number.precision(.fractionLength(0...2))))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let hash = lora.hash {
                                Text(hash)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            if let raw = metadata.rawParameters, !raw.isEmpty {
                DisclosureGroup("raw parameters", isExpanded: $showsRawParameters) {
                    Text(raw)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
            }
        }
    }

    private func metadataText(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .monospacedDigit()
                .textSelection(.enabled)
        }
    }
}

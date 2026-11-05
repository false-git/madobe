import SwiftUI

struct MissingPurgeSheet: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var allowsLargeDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch library.purgeState {
            case .idle:
                EmptyView()

            case .preparing:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("削除対象を確認しています…")
                }

            case .executing:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("削除しています…")
                }

            case .failed(let message):
                Label("削除できませんでした", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("閉じる") {
                        library.cancelMissingPurge()
                        dismiss()
                    }
                }

            case .ready(let plan):
                readyView(plan)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: library.purgeState) { _, state in
            if case .preparing = state {
                allowsLargeDeletion = false
            }
        }
        .interactiveDismissDisabled(isExecuting)
    }

    private var isExecuting: Bool {
        if case .executing = library.purgeState {
            return true
        }
        return false
    }

    @ViewBuilder
    private func readyView(_ plan: MissingPurgePlan) -> some View {
        Text("実体なしをライブラリから削除")
            .font(.headline)

        if plan.targets.isEmpty {
            Text("削除対象はありません。")
                .font(.callout)
        } else {
            Text("対象: \(plan.targets.count)件")
                .font(.title3.monospacedDigit())
        }

        if plan.excludedUnreachable > 0 || plan.excludedPresent > 0 {
            VStack(alignment: .leading, spacing: 2) {
                if plan.excludedUnreachable > 0 {
                    Text("到達できないため対象外: \(plan.excludedUnreachable)件")
                }
                if plan.excludedPresent > 0 {
                    Text("実体が見つかったため対象外: \(plan.excludedPresent)件")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        if !plan.targets.isEmpty {
            Text("元の画像ファイルは削除されません。この操作は取り消せません。")
                .font(.callout)
                .foregroundStyle(.secondary)

            if plan.targets.count > 100 {
                Toggle("100件を超える削除を実行します", isOn: $allowsLargeDeletion)
                    .font(.callout)
            }
        }

        HStack {
            Spacer()

            Button("キャンセル") {
                library.cancelMissingPurge()
                dismiss()
            }

            if !plan.targets.isEmpty {
                Button(role: .destructive) {
                    Task { @MainActor in
                        let succeeded = await library.executeMissingPurge(plan)
                        if succeeded {
                            dismiss()
                        }
                    }
                } label: {
                    Text("\(plan.targets.count)件を削除")
                }
                .disabled(plan.targets.count > 100 && !allowsLargeDeletion)
            }
        }
    }
}

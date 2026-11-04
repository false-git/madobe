import SwiftUI

struct FeedbackOverlay: View {
    let feedback: TransientFeedback?
    let onDismiss: () -> Void

    var body: some View {
        if let feedback {
            HStack(spacing: 8) {
                Image(systemName: iconName(for: feedback.style))
                    .foregroundStyle(color(for: feedback.style))
                Text(feedback.message)
                    .font(.callout)
                    .lineLimit(2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .stroke(.quaternary, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .onTapGesture(perform: onDismiss)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private func iconName(for style: TransientFeedback.Style) -> String {
        switch style {
        case .success:
            return "checkmark.circle.fill"
        case .info:
            return "info.circle.fill"
        case .error:
            return "exclamationmark.triangle.fill"
        }
    }

    private func color(for style: TransientFeedback.Style) -> Color {
        switch style {
        case .success:
            return .green
        case .info:
            return .accentColor
        case .error:
            return .red
        }
    }
}

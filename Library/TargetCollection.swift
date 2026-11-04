import Foundation

struct TransientFeedback: Identifiable, Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case success
        case info
        case error
    }

    let id: UUID
    let message: String
    let style: Style

    init(message: String, style: Style = .success) {
        id = UUID()
        self.message = message
        self.style = style
    }
}

enum TargetAddOutcome: Equatable, Sendable {
    case noTarget
    case added(collectionName: String, added: Int, skipped: Int)
    case failed(String)
}

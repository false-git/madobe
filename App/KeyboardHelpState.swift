import Foundation
import Observation

struct KeyboardHelpRequest: Equatable, Sendable {
    let windowNumber: Int
    let nonce: Int
}

/// キーボードショートカット一覧の表示要求。要求したウィンドウだけにシートを出す。
@MainActor
@Observable
final class KeyboardHelpState {
    private(set) var request: KeyboardHelpRequest?
    private var nextNonce = 0

    func present(from windowNumber: Int) {
        nextNonce += 1
        request = KeyboardHelpRequest(windowNumber: windowNumber, nonce: nextNonce)
    }

    func dismiss() {
        request = nil
    }

    func isPresented(for windowNumber: Int) -> Bool {
        request?.windowNumber == windowNumber
    }
}

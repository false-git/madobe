import Foundation
import Testing
@testable import Madobe

@Suite("Keyboard shortcut help")
struct KeyboardShortcutTests {
    @Test("catalog matches the viewer and grid tables")
    func catalogMatchesSpec() {
        let sections = KeyboardShortcutCatalog.sections
        #expect(sections.map(\.title) == ["ビューア", "グリッド"])

        let viewer = sections[0]
        #expect(viewer.entries.map(\.keys) == [
            "→ / ←（または J / K）",
            "Space",
            "P",
            "F",
            "1〜5 / 0",
            "T",
            "C",
            "I",
            "⌘+ / ⌘-",
            "⌘0",
            "W / A / S / D",
            "⌃⌘F",
            "Esc",
            "⌘F",
            "?",
        ])
        #expect(viewer.entries.map(\.action) == [
            "次／前の画像",
            "スライドショー開始／一時停止",
            "動画の再生／一時停止（動画のみ。画像では何もしない）",
            "お気に入り切替",
            "★を付ける（0は解除）",
            "タグ付け入力を開く",
            "ターゲットコレクションへ追加（追加済みの場合はその旨を表示）",
            "情報オーバーレイ切替",
            "ズームイン／アウト（画像のみ。JIS配列では `=` 側も受ける）",
            "全体フィットへ戻す（画像のみ）",
            "上／左／下／右へパン（画像の自由ズーム中のみ）",
            "フルスクリーン切替",
            "ビューアを閉じる／一覧へ戻る",
            "検索フィールドへ移動",
            "キーボードショートカット一覧を表示",
        ])

        let grid = sections[1]
        #expect(grid.entries.map(\.keys) == [
            "← / →",
            "↑ / ↓",
            "Return",
            "F",
            "1〜5 / 0",
            "T",
            "C",
            "?",
        ])
        #expect(grid.entries.map(\.action) == [
            "前／次の画像を選択",
            "1行上／下の画像を選択（現在の列数に合わせる）",
            "ビューアを開く",
            "お気に入り切替",
            "★を付ける（0は解除）",
            "タグ入力へ移動",
            "選択中画像をターゲットコレクションへ追加",
            "キーボードショートカット一覧を表示",
        ])
    }

    @Test("question mark opens help only outside text input")
    func questionMarkTrigger() {
        #expect(KeyboardShortcutTrigger.shouldPresentHelp(characters: "?", isTextInput: false))
        #expect(!KeyboardShortcutTrigger.shouldPresentHelp(characters: "?", isTextInput: true))
        #expect(!KeyboardShortcutTrigger.shouldPresentHelp(characters: "/", isTextInput: false))
        #expect(!KeyboardShortcutTrigger.shouldPresentHelp(characters: nil, isTextInput: false))
    }

    @Test("help requests target only the requesting window")
    @MainActor
    func requestsByWindow() {
        let state = KeyboardHelpState()
        #expect(state.request == nil)

        state.present(from: 10)
        #expect(state.isPresented(for: 10))
        #expect(!state.isPresented(for: 20))
        let firstNonce = state.request?.nonce

        state.present(from: 10)
        #expect(state.request?.nonce != firstNonce)

        state.present(from: 20)
        #expect(state.isPresented(for: 20))
        #expect(!state.isPresented(for: 10))

        state.dismiss()
        #expect(state.request == nil)
        #expect(!state.isPresented(for: 20))
    }
}

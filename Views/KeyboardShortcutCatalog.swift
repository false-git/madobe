import Foundation

struct KeyboardShortcutEntry: Identifiable, Equatable, Sendable {
    let id: String
    let keys: String
    let action: String
}

struct KeyboardShortcutSection: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let entries: [KeyboardShortcutEntry]
}

/// SPEC §9.3 の表を唯一の表示データ源にする。
enum KeyboardShortcutCatalog {
    static let sections: [KeyboardShortcutSection] = [
        KeyboardShortcutSection(
            id: "viewer",
            title: "ビューア",
            entries: [
                entry("→ / ←（または J / K）", "次／前の画像"),
                entry("Space", "スライドショー開始／一時停止"),
                entry("P", "動画の再生／一時停止（動画のみ。画像では何もしない）"),
                entry("F", "お気に入り切替"),
                entry("1〜5 / 0", "★を付ける（0は解除）"),
                entry("T", "タグ付け入力を開く"),
                entry("C", "ターゲットコレクションへ追加（追加済みの場合はその旨を表示）"),
                entry("I", "情報オーバーレイ切替"),
                entry("⌘+ / ⌘-", "ズームイン／アウト（画像のみ。JIS配列では `=` 側も受ける）"),
                entry("⌘0", "全体フィットへ戻す（画像のみ）"),
                entry("W / A / S / D", "上／左／下／右へパン（画像の自由ズーム中のみ）"),
                entry("⌃⌘F", "フルスクリーン切替"),
                entry("Esc", "ビューアを閉じる／一覧へ戻る"),
                entry("⌘F", "検索フィールドへ移動"),
                entry("?", "キーボードショートカット一覧を表示"),
            ]
        ),
        KeyboardShortcutSection(
            id: "grid",
            title: "グリッド",
            entries: [
                entry("← / →", "前／次の画像を選択"),
                entry("↑ / ↓", "1行上／下の画像を選択（現在の列数に合わせる）"),
                entry("Return", "ビューアを開く"),
                entry("F", "お気に入り切替"),
                entry("1〜5 / 0", "★を付ける（0は解除）"),
                entry("T", "タグ入力へ移動"),
                entry("C", "選択中画像をターゲットコレクションへ追加"),
                entry("?", "キーボードショートカット一覧を表示"),
            ]
        ),
    ]

    private static func entry(_ keys: String, _ action: String) -> KeyboardShortcutEntry {
        KeyboardShortcutEntry(id: "\(keys)|\(action)", keys: keys, action: action)
    }
}

enum KeyboardShortcutTrigger {
    /// テキスト入力中は文字入力を優先し、`?` で一覧を開かない。
    static func shouldPresentHelp(characters: String?, isTextInput: Bool) -> Bool {
        !isTextInput && characters == "?"
    }
}

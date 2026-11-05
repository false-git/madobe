import Foundation

/// グリッド・ビューアの並び順。絞り込み（`LibraryFilter`）とは独立して指定する。
enum LibrarySortOrder: String, CaseIterable, Hashable, Sendable {
    /// コレクションの手動順。コレクション以外ではファイル名順にフォールバックする。
    case manual
    case fileName
    /// 追加日時の新しい順。既存の保存値との互換のため、このケースを降順として残す。
    case addedAt
    /// 追加日時の古い順。
    case addedAtAscending
    /// ファイル日時の新しい順。既存の保存値との互換のため、このケースを降順として残す。
    case fileDate
    /// ファイル日時の古い順。
    case fileDateAscending
    case rating
    /// セッション内で固定のシャッフル。実際の並べ替えはLibraryStore側で行う。
    case random
}

import Foundation

/// グリッド・ビューアの並び順。絞り込み（`LibraryFilter`）とは独立して指定する。
enum LibrarySortOrder: String, CaseIterable, Hashable, Sendable {
    /// コレクションの手動順。コレクション以外ではファイル名順にフォールバックする。
    case manual
    case fileName
    case addedAt
    case fileDate
    case rating
    /// セッション内で固定のシャッフル。実際の並べ替えはLibraryStore側で行う。
    case random
}

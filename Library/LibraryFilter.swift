import Foundation

/// サイドバーの絞り込み条件。M2では単一条件を選ぶ。
enum LibraryFilter: Hashable, Sendable {
    case all
    case favorites
    case ratingAtLeast(Int)
    case recentlyAdded
    case recentlyViewed
    case missing
    case folder(Int64)
    case tag(Int64)
    case collection(Int64)
}

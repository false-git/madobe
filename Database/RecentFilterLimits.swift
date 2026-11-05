import Foundation

/// 「最近追加」「最近見た」の共通条件。
enum RecentFilterLimits {
    /// 実行時点から7日（168時間）。
    static let window: TimeInterval = 168 * 60 * 60
    /// 新しい順に最大200件。
    static let limit = 200
}

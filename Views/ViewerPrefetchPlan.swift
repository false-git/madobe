import Foundation

/// ビューアの先読み枚数。M9-4でスライドショー中の前方5枚をやめ、
/// 通常時と同じ設定値（既定3枚）を使う。
enum ViewerPrefetchPlan {
    static func forwardCount(isPlaying: Bool, configured: Int) -> Int {
        // 再生中も前方は設定値のまま。旧実装のmax(5, 設定値)は使わない。
        max(1, configured)
    }

    static func backwardCount(configured: Int) -> Int {
        max(1, configured)
    }
}

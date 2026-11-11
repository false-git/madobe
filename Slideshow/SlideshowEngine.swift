import Foundation

/// コレクション切り替え時に受け取る再生候補。
struct SlideshowSequenceSource: Sendable, Equatable {
    let imageIDs: [Int64]
    let canShuffle: Bool
}

enum SlideshowMediaKind: Sendable, Equatable {
    case image
    case video
}

/// スライドショーの自動送り候補を計算する純粋関数。
enum SlideshowEngine {
    /// 現在位置より後の候補を順に返す。ループのときだけ先頭へ戻る。
    static func nextIndices(
        after currentIndex: Int,
        count: Int,
        endBehavior: SlideshowEndBehavior
    ) -> [Int] {
        guard count > 0 else { return [] }

        let current = min(max(currentIndex, 0), count - 1)
        var candidates = Array((current + 1)..<count)
        if endBehavior == .loop {
            candidates.append(contentsOf: 0..<(current + 1))
        }
        return candidates
    }
}

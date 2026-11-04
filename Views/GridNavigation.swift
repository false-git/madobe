import Foundation

enum GridNavigation {
    enum Direction: Sendable {
        case left
        case right
        case up
        case down
    }

    /// 現在の選択位置から、グリッドの列数を考慮した移動先インデックスを返す。
    /// 端では同じインデックスを返す。未選択なら右／下は先頭、左／上は末尾。
    static func targetIndex(
        current: Int?,
        itemCount: Int,
        columnCount: Int,
        direction: Direction
    ) -> Int? {
        guard itemCount > 0 else { return nil }

        guard let current else {
            switch direction {
            case .left, .up:
                return itemCount - 1
            case .right, .down:
                return 0
            }
        }

        let columns = max(1, columnCount)
        let clampedCurrent = min(max(current, 0), itemCount - 1)

        let candidate: Int
        switch direction {
        case .left:
            candidate = clampedCurrent - 1
        case .right:
            candidate = clampedCurrent + 1
        case .up:
            candidate = clampedCurrent - columns
        case .down:
            candidate = clampedCurrent + columns
        }

        return min(max(candidate, 0), itemCount - 1)
    }
}

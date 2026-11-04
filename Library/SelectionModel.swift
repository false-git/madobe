import Foundation

enum SelectionModifiers: Sendable {
    case replace
    case toggle
    case range
}

struct SelectionState: Equatable, Sendable {
    var ids: Set<Int64> = []
    var anchorID: Int64?
    var primaryID: Int64?

    static let empty = SelectionState()

    var isEmpty: Bool { ids.isEmpty }
}

/// グリッドの選択ロジック。UIから独立させてテストできるようにする。
enum SelectionModel {
    static func select(
        id: Int64,
        in orderedIDs: [Int64],
        state: SelectionState,
        modifiers: SelectionModifiers
    ) -> SelectionState {
        guard orderedIDs.contains(id) else { return state }

        switch modifiers {
        case .replace:
            return SelectionState(ids: [id], anchorID: id, primaryID: id)

        case .toggle:
            var ids = state.ids
            if ids.contains(id) {
                ids.remove(id)
                let primary: Int64?
                if state.primaryID == id {
                    primary = orderedIDs.first(where: { ids.contains($0) })
                } else {
                    primary = state.primaryID
                }
                return SelectionState(ids: ids, anchorID: id, primaryID: primary)
            }

            ids.insert(id)
            return SelectionState(ids: ids, anchorID: id, primaryID: id)

        case .range:
            guard let anchorID = state.anchorID,
                  let anchorIndex = orderedIDs.firstIndex(of: anchorID),
                  let targetIndex = orderedIDs.firstIndex(of: id) else {
                return SelectionState(ids: [id], anchorID: id, primaryID: id)
            }

            let range = anchorIndex <= targetIndex
                ? anchorIndex...targetIndex
                : targetIndex...anchorIndex
            let ids = Set(orderedIDs[range])
            return SelectionState(ids: ids, anchorID: anchorID, primaryID: id)
        }
    }
}

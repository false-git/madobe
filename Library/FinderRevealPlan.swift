import Foundation

/// Finderに表示するときのメニュー構造。
enum FinderRevealAction: Equatable, Sendable {
    case disabled
    case reveal([String])
    case submenu(paths: [String])
}

enum FinderRevealPlan {
    static func make(
        targetImageIDs: [Int64],
        itemsByID: [Int64: LibraryItem],
        livePathsByImageID: [Int64: [String]]
    ) -> FinderRevealAction {
        let uniqueIDs = unique(targetImageIDs)
        guard !uniqueIDs.isEmpty else { return .disabled }

        if uniqueIDs.count == 1, let imageID = uniqueIDs.first {
            guard let item = itemsByID[imageID], !item.isMissing else {
                return .disabled
            }

            let cached = livePathsByImageID[imageID] ?? []
            let paths = cached.isEmpty
                ? item.sourcePath.map { [$0] } ?? []
                : cached
            guard !paths.isEmpty else { return .disabled }

            return paths.count > 1 ? .submenu(paths: paths) : .reveal(paths)
        }

        var paths: [String] = []
        var seen = Set<String>()
        for imageID in uniqueIDs {
            guard let item = itemsByID[imageID], !item.isMissing,
                  let path = item.sourcePath,
                  seen.insert(path).inserted else {
                continue
            }
            paths.append(path)
        }

        return paths.isEmpty ? .disabled : .reveal(paths)
    }

    private static func unique(_ values: [Int64]) -> [Int64] {
        var result: [Int64] = []
        var seen = Set<Int64>()
        for value in values where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }
}

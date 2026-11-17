import Foundation

struct FinderRevealTarget: Hashable, Sendable {
    let path: String
    let isDirectory: Bool
}

/// Finderに表示するときのメニュー構造。
enum FinderRevealAction: Equatable, Sendable {
    case disabled
    case reveal([FinderRevealTarget])
    case submenu(targets: [FinderRevealTarget])
}

enum FinderRevealPlan {
    static func make(
        targetImageIDs: [Int64],
        itemsByID: [Int64: LibraryItem],
        livePathsByImageID: [Int64: [String]],
        directoryExists: (String) -> Bool
    ) -> FinderRevealAction {
        let uniqueIDs = unique(targetImageIDs)
        guard !uniqueIDs.isEmpty else { return .disabled }

        if uniqueIDs.count == 1, let imageID = uniqueIDs.first {
            guard let item = itemsByID[imageID] else { return .disabled }

            if item.liveFileCount > 0 {
                let cached = livePathsByImageID[imageID] ?? []
                let paths = cached.isEmpty
                    ? item.sourcePath.map { [$0] } ?? []
                    : cached
                let targets = fileTargets(
                    paths: paths,
                    directoryExists: directoryExists
                )
                guard !targets.isEmpty else {
                    return .disabled
                }

                return targets.count > 1
                    ? .submenu(targets: targets)
                    : .reveal(targets)
            }

            guard let directory = existingParentDirectory(
                of: item.sourcePath,
                directoryExists: directoryExists
            ) else {
                return .disabled
            }
            return .reveal([
                FinderRevealTarget(path: directory, isDirectory: true),
            ])
        }

        var targets: [FinderRevealTarget] = []
        var seen = Set<FinderRevealTarget>()
        for imageID in uniqueIDs {
            guard let item = itemsByID[imageID],
                  let path = item.sourcePath else {
                continue
            }

            if item.liveFileCount > 0 {
                for target in fileTargets(
                    paths: [path],
                    directoryExists: directoryExists
                ) where seen.insert(target).inserted {
                    targets.append(target)
                }
            } else if let directory = existingParentDirectory(
                of: path,
                directoryExists: directoryExists
            ) {
                let target = FinderRevealTarget(
                    path: directory,
                    isDirectory: true
                )
                if seen.insert(target).inserted {
                    targets.append(target)
                }
            }
        }

        return targets.isEmpty ? .disabled : .reveal(targets)
    }

    /// 親ディレクトリが実行時に存在するファイルだけを対象にする。
    private static func fileTargets(
        paths: [String],
        directoryExists: (String) -> Bool
    ) -> [FinderRevealTarget] {
        var targets: [FinderRevealTarget] = []
        var seen = Set<FinderRevealTarget>()

        for path in paths {
            guard existingParentDirectory(of: path, directoryExists: directoryExists) != nil else {
                continue
            }
            let target = FinderRevealTarget(path: path, isDirectory: false)
            if seen.insert(target).inserted {
                targets.append(target)
            }
        }

        return targets
    }

    static func parentDirectory(of path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: false)
            .deletingLastPathComponent()
            .path
    }

    private static func existingParentDirectory(
        of path: String?,
        directoryExists: (String) -> Bool
    ) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let parent = parentDirectory(of: path)
        guard !parent.isEmpty, parent != path else { return nil }
        return directoryExists(parent) ? parent : nil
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

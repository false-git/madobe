import Foundation

/// サイドバーのフォルダ節に出すグループ。親ディレクトリ単位でまとめる。
struct FolderSidebarGroup: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let depth: Int
    var folders: [FolderSidebarFolder]
    var isExpanded: Bool

    /// 配下（子孫を含む）の登録フォルダID。件数の合計に使う。
    var allFolderIDs: [Int64] {
        folders.flatMap { folder in
            [folder.id] + (folder.childGroup?.allFolderIDs ?? [])
        }
    }
}

struct FolderSidebarFolder: Identifiable, Equatable, Sendable {
    let id: Int64
    let displayName: String
    let depth: Int
    var childGroup: FolderSidebarGroup?
}

enum FolderSidebarRow: Identifiable, Equatable, Sendable {
    case groupHeader(FolderSidebarGroup)
    case folder(FolderSidebarFolder)

    var id: String {
        switch self {
        case .groupHeader(let group):
            return "group:\(group.id)"
        case .folder(let folder):
            return "folder:\(folder.id)"
        }
    }
}

/// 登録フォルダを親ディレクトリごとにグループ化し、サイドバーの行へ平坦化する。
/// 保存済みパスだけを使い、ファイルシステムへは問い合わせない。
enum FolderSidebarTree {
    static func makeRows(
        folders: [FolderRecord],
        collapsedGroupIDs: Set<String>
    ) -> [FolderSidebarRow] {
        let nodes = folders.compactMap(FolderNode.init)
        guard !nodes.isEmpty else { return [] }

        let nodesByPath = Dictionary(
            uniqueKeysWithValues: nodes.map { ($0.path, $0) }
        )
        let nodesByParent = Dictionary(grouping: nodes, by: \.parentPath)

        // 親ディレクトリが登録フォルダのグループは、そのフォルダ行に統合する。
        // 見出しを出すのは、親ディレクトリが未登録のグループだけ。
        let registeredPaths = Set(nodesByPath.keys)
        let rootParentPaths = Set(nodes.map(\.parentPath))
            .subtracting(registeredPaths)
            .sorted { isOrderedBefore($0, $1) }
        let labels = labels(for: rootParentPaths)

        let groups = rootParentPaths.map { parentPath in
            makeGroup(
                parentPath: parentPath,
                folderDepth: 1,
                nodesByParent: nodesByParent,
                collapsedGroupIDs: collapsedGroupIDs,
                labels: labels
            )
        }
        .sorted { isOrderedBefore($0.label, $1.label) }

        var rows: [FolderSidebarRow] = []
        for group in groups {
            rows.append(.groupHeader(group))
            guard group.isExpanded else { continue }
            appendFolders(group.folders, to: &rows)
        }
        return rows
    }

    /// フォルダの親ディレクトリ。空でない限り `/` 区切りの絶対パスを返す。
    static func parentPath(of folderPath: String) -> String {
        let url = URL(fileURLWithPath: folderPath, isDirectory: true)
            .standardizedFileURL
        return PathNormalizer.path(url.deletingLastPathComponent().path)
    }

    /// グループの識別子。開閉状態の保存キーにも使う。
    static func groupID(forParentOf folderPath: String) -> String {
        parentPath(of: folderPath)
    }

    private struct FolderNode {
        let id: Int64
        let path: String
        let displayName: String
        let parentPath: String

        init?(_ folder: FolderRecord) {
            guard let id = folder.id else { return nil }
            let path = PathNormalizer.path(folder.path)
            self.id = id
            self.path = path
            self.displayName = folder.label
                ?? URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
            self.parentPath = FolderSidebarTree.parentPath(of: path)
        }
    }

    private static func makeGroup(
        parentPath: String,
        folderDepth: Int,
        nodesByParent: [String: [FolderNode]],
        collapsedGroupIDs: Set<String>,
        labels: [String: String]
    ) -> FolderSidebarGroup {
        let members = (nodesByParent[parentPath] ?? [])
            .sorted { lhs, rhs in
                if lhs.displayName == rhs.displayName {
                    return lhs.id < rhs.id
                }
                return isOrderedBefore(lhs.displayName, rhs.displayName)
            }

        let folders = members.map { node -> FolderSidebarFolder in
            let childGroup = nodesByParent[node.path] == nil
                ? nil
                : makeGroup(
                    parentPath: node.path,
                    folderDepth: folderDepth + 1,
                    nodesByParent: nodesByParent,
                    collapsedGroupIDs: collapsedGroupIDs,
                    labels: labels
                )

            return FolderSidebarFolder(
                id: node.id,
                displayName: node.displayName,
                depth: folderDepth,
                childGroup: childGroup
            )
        }

        return FolderSidebarGroup(
            id: parentPath,
            label: labels[parentPath] ?? lastComponent(of: parentPath),
            depth: max(0, folderDepth - 1),
            folders: folders,
            isExpanded: !collapsedGroupIDs.contains(parentPath)
        )
    }

    private static func appendFolders(
        _ folders: [FolderSidebarFolder],
        to rows: inout [FolderSidebarRow]
    ) {
        for folder in folders {
            rows.append(.folder(folder))
            if let childGroup = folder.childGroup, childGroup.isExpanded {
                appendFolders(childGroup.folders, to: &rows)
            }
        }
    }

    /// 同名の親が複数ある場合だけ、末尾の構成要素を増やして区別する。
    private static func labels(for paths: [String]) -> [String: String] {
        guard !paths.isEmpty else { return [:] }

        let components = paths.map { pathComponents($0) }
        let maxLevel = components.map(\.count).max() ?? 1
        var labels: [String: String] = [:]
        var unresolved = Set(paths.indices)
        var level = 1

        while !unresolved.isEmpty, level <= maxLevel {
            var candidates: [Int: String] = [:]
            for index in unresolved {
                let parts = components[index]
                let take = min(level, parts.count)
                candidates[index] = parts.suffix(take).joined(separator: "/")
            }

            let counts = Dictionary(grouping: candidates.values, by: { $0 })
                .mapValues(\.count)
            var resolved: [Int] = []
            for index in unresolved {
                guard let candidate = candidates[index],
                      counts[candidate] == 1 else {
                    continue
                }
                labels[paths[index]] = candidate
                resolved.append(index)
            }
            unresolved.subtract(resolved)
            level += 1
        }

        for index in unresolved {
            labels[paths[index]] = paths[index].isEmpty ? "/" : paths[index]
        }
        return labels
    }

    private static func pathComponents(_ path: String) -> [String] {
        let components = URL(fileURLWithPath: path)
            .pathComponents
            .filter { $0 != "/" }
        return components.isEmpty ? [path.isEmpty ? "/" : path] : components
    }

    private static func lastComponent(of path: String) -> String {
        let components = pathComponents(path)
        return components.last ?? path
    }

    private static func isOrderedBefore(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }
}

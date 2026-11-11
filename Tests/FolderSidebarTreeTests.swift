import Foundation
import Testing
@testable import Madobe

@Suite("Folder sidebar tree")
struct FolderSidebarTreeTests {
    @Test("folders with the same parent share a group")
    func groupsByParent() {
        let rows = FolderSidebarTree.makeRows(
            folders: [
                folder("/data/a/one", id: 1),
                folder("/data/a/two", id: 2),
                folder("/data/b/three", id: 3),
            ],
            collapsedGroupIDs: []
        )

        let groups = groupHeaders(in: rows)
        #expect(groups.map(\.label) == ["a", "b"])
        #expect(groups[0].folders.map(\.displayName) == ["one", "two"])
        #expect(groups[1].folders.map(\.displayName) == ["three"])
        #expect(folderRows(in: rows).map(\.displayName) == ["one", "two", "three"])
    }

    @Test("groups are sorted by localized label and folders by name")
    func sorting() {
        let rows = FolderSidebarTree.makeRows(
            folders: [
                folder("/data/zeta/b", id: 1),
                folder("/data/zeta/a", id: 2),
                folder("/data/alpha/d", id: 3),
                folder("/data/alpha/c", id: 4),
            ],
            collapsedGroupIDs: []
        )

        #expect(groupHeaders(in: rows).map(\.label) == ["alpha", "zeta"])
        #expect(folderRows(in: rows).map(\.displayName) == ["c", "d", "a", "b"])
    }

    @Test("same parent names on different volumes are disambiguated")
    func volumeLabels() {
        let rows = FolderSidebarTree.makeRows(
            folders: [
                folder("/Volumes/disk/images/a", id: 1),
                folder("/Volumes/share/images/b", id: 2),
            ],
            collapsedGroupIDs: []
        )

        #expect(groupHeaders(in: rows).map(\.label) == ["disk/images", "share/images"])
    }

    @Test("labels grow beyond two levels when needed")
    func deeperLabels() {
        let rows = FolderSidebarTree.makeRows(
            folders: [
                folder("/Volumes/a/photos/x", id: 1),
                folder("/Volumes/b/a/photos/y", id: 2),
            ],
            collapsedGroupIDs: []
        )

        #expect(Set(groupHeaders(in: rows).map(\.label)) == [
            "Volumes/a/photos",
            "b/a/photos",
        ])
    }

    @Test("a registered ancestor stays a selectable folder row")
    func ancestorFolder() {
        let rows = FolderSidebarTree.makeRows(
            folders: [
                folder("/data/lib", id: 1),
                folder("/data/lib/sub", id: 2),
            ],
            collapsedGroupIDs: []
        )

        let groups = groupHeaders(in: rows)
        #expect(groups.count == 1)
        #expect(groups[0].label == "data")
        #expect(groups[0].folders.map(\.id) == [1])

        let folders = folderRows(in: rows)
        #expect(folders.map(\.id) == [1, 2])
        #expect(folders.map(\.depth) == [1, 2])
        #expect(folders[0].childGroup?.id == "/data/lib")
        #expect(folders[0].childGroup?.folders.map(\.id) == [2])
    }

    @Test("collapsing a group hides its folders")
    func collapseGroup() {
        let rows = FolderSidebarTree.makeRows(
            folders: [
                folder("/data/a/one", id: 1),
                folder("/data/a/two", id: 2),
            ],
            collapsedGroupIDs: ["/data/a"]
        )

        #expect(groupHeaders(in: rows).map(\.isExpanded) == [false])
        #expect(folderRows(in: rows).isEmpty)
    }

    @Test("collapsing a child group hides only its children")
    func collapseChildGroup() {
        let rows = FolderSidebarTree.makeRows(
            folders: [
                folder("/data/lib", id: 1),
                folder("/data/lib/sub", id: 2),
            ],
            collapsedGroupIDs: ["/data/lib"]
        )

        #expect(folderRows(in: rows).map(\.id) == [1])
        #expect(groupHeaders(in: rows)[0].folders[0].childGroup?.isExpanded == false)
    }

    @Test("group ids include ancestors and descendants for counts")
    func groupFolderIDs() {
        let rows = FolderSidebarTree.makeRows(
            folders: [
                folder("/data/lib", id: 1),
                folder("/data/lib/sub", id: 2),
                folder("/data/lib/sub/deep", id: 3),
            ],
            collapsedGroupIDs: []
        )

        let group = groupHeaders(in: rows)[0]
        #expect(group.allFolderIDs == [1, 2, 3])
        #expect(folderRows(in: rows).map(\.depth) == [1, 2, 3])
        #expect(groupHeaders(in: rows).count == 1)
    }

    @Test("empty input produces no rows")
    func emptyFolders() {
        let rows = FolderSidebarTree.makeRows(folders: [], collapsedGroupIDs: [])
        #expect(rows.isEmpty)
    }
}

private func folder(
    _ path: String,
    id: Int64,
    label: String? = nil
) -> FolderRecord {
    FolderRecord(
        id: id,
        path: path,
        label: label,
        addedAt: "2026-01-01T00:00:00Z",
        lastScannedAt: nil,
        lastScanError: nil
    )
}

private func groupHeaders(in rows: [FolderSidebarRow]) -> [FolderSidebarGroup] {
    rows.compactMap { row in
        if case .groupHeader(let group) = row {
            return group
        }
        return nil
    }
}

private func folderRows(in rows: [FolderSidebarRow]) -> [FolderSidebarFolder] {
    rows.compactMap { row in
        if case .folder(let folder) = row {
            return folder
        }
        return nil
    }
}

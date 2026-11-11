import Foundation
import Testing
@testable import Madobe

@Suite("Finder reveal")
struct FinderRevealTests {
    @Test("a single live path is revealed directly")
    func singlePath() {
        let item = makeItem(id: 1, path: "/tmp/a.png", liveFileCount: 1)
        let action = FinderRevealPlan.make(
            targetImageIDs: [1],
            itemsByID: [1: item],
            livePathsByImageID: [:]
        )
        #expect(action == .reveal(["/tmp/a.png"]))
    }

    @Test("multiple live paths become a submenu")
    func multiplePaths() {
        let item = makeItem(id: 1, path: "/tmp/a.png", liveFileCount: 2)
        let action = FinderRevealPlan.make(
            targetImageIDs: [1],
            itemsByID: [1: item],
            livePathsByImageID: [1: ["/tmp/a.png", "/tmp/b.png"]]
        )
        #expect(action == .submenu(paths: ["/tmp/a.png", "/tmp/b.png"]))
    }

    @Test("an unloaded multi-path image falls back to its representative")
    func fallsBackToRepresentative() {
        let item = makeItem(id: 1, path: "/tmp/a.png", liveFileCount: 3)
        let action = FinderRevealPlan.make(
            targetImageIDs: [1],
            itemsByID: [1: item],
            livePathsByImageID: [:]
        )
        #expect(action == .reveal(["/tmp/a.png"]))
    }

    @Test("missing images are disabled")
    func missingImage() {
        let item = makeItem(id: 1, path: "/tmp/a.png", isMissing: true, liveFileCount: 0)
        let action = FinderRevealPlan.make(
            targetImageIDs: [1],
            itemsByID: [1: item],
            livePathsByImageID: [1: ["/tmp/a.png"]]
        )
        #expect(action == .disabled)
    }

    @Test("multiple images reveal their representatives and skip missing ones")
    func multipleImages() {
        let first = makeItem(id: 1, path: "/tmp/a.png", liveFileCount: 1)
        let second = makeItem(id: 2, path: "/tmp/b.png", liveFileCount: 1)
        let missing = makeItem(id: 3, path: "/tmp/c.png", isMissing: true, liveFileCount: 0)
        let action = FinderRevealPlan.make(
            targetImageIDs: [1, 2, 3, 1],
            itemsByID: [1: first, 2: second, 3: missing],
            livePathsByImageID: [:]
        )
        #expect(action == .reveal(["/tmp/a.png", "/tmp/b.png"]))
    }

    @Test("duplicate representative paths are removed")
    func deduplicatesPaths() {
        let first = makeItem(id: 1, path: "/tmp/same.png", liveFileCount: 1)
        let second = makeItem(id: 2, path: "/tmp/same.png", liveFileCount: 1)
        let action = FinderRevealPlan.make(
            targetImageIDs: [1, 2],
            itemsByID: [1: first, 2: second],
            livePathsByImageID: [:]
        )
        #expect(action == .reveal(["/tmp/same.png"]))
    }

    @Test("empty selections and images without a path are disabled")
    func disabledCases() {
        let noPath = makeItem(id: 1, path: nil, liveFileCount: 0)
        #expect(FinderRevealPlan.make(
            targetImageIDs: [],
            itemsByID: [1: noPath],
            livePathsByImageID: [:]
        ) == .disabled)
        #expect(FinderRevealPlan.make(
            targetImageIDs: [1],
            itemsByID: [1: noPath],
            livePathsByImageID: [:]
        ) == .disabled)
    }

    @Test("live file paths exclude missing rows and follow representative order")
    func queriesLivePaths() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderAURL = try makeFolder(temporary, name: "folder-a")
        let folderBURL = try makeFolder(temporary, name: "folder-b")
        let folderAID = try await insertFolder(temporary.database, path: folderAURL.path)
        let folderBID = try await insertFolder(temporary.database, path: folderBURL.path)

        let imageID = try await insertImage(temporary.database, sha256: "finder-paths")
        let pathA = folderAURL.appending(path: "a.png").path
        let pathB = folderBURL.appending(path: "b.png").path
        let pathUnregistered = temporary.directory.appending(path: "outside/c.png").path
        let pathMissing = folderAURL.appending(path: "missing.png").path

        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: pathB,
            folderID: folderBID
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: pathUnregistered,
            folderID: nil
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: pathA,
            folderID: folderAID
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: pathMissing,
            folderID: folderAID,
            isMissing: true
        )

        let paths = try await temporary.database.fetchLiveFilePaths(imageIDs: [imageID])
        #expect(paths[imageID] == [pathA, pathB, pathUnregistered])
        #expect(try await temporary.database.fetchLiveFilePaths(imageIDs: []).isEmpty)
    }
}

private func makeItem(
    id: Int64,
    path: String?,
    isMissing: Bool = false,
    liveFileCount: Int
) -> LibraryItem {
    LibraryItem(
        imageID: id,
        sha256: "sha-\(id)",
        width: 10,
        height: 10,
        format: "png",
        mediaType: .image,
        durationMS: nil,
        rating: 0,
        isFavorite: false,
        addedAt: "2026-01-01T00:00:00.000Z",
        lastViewedAt: nil,
        viewCount: 0,
        sourceFileID: 1,
        sourcePath: path,
        sourceFileName: path.map { ($0 as NSString).lastPathComponent },
        sourceFolderID: nil,
        sourceSize: 100,
        sourceMTime: 100,
        isMissing: isMissing,
        liveFileCount: liveFileCount
    )
}

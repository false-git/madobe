import Foundation
import Testing
@testable import Madobe

@Suite("Viewer missing confirmation")
struct ViewerMissingTests {
    @Test("a missing file under a reachable root becomes missing")
    @MainActor
    func marksMissingFile() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanup() }

        let item = try #require(fixture.store.items.first)
        let changed = await fixture.store.confirmMissingFromViewer(item: item)

        #expect(changed)
        #expect(fixture.store.items.first?.isMissing == true)
        #expect(fixture.store.count(for: .missing) == 1)
    }

    @Test("a missing parent under a reachable root also becomes missing")
    @MainActor
    func marksMissingParent() async throws {
        let fixture = try await makeFixture(parentExists: false)
        defer { fixture.cleanup() }

        let item = try #require(fixture.store.items.first)
        let changed = await fixture.store.confirmMissingFromViewer(item: item)

        #expect(changed)
        #expect(fixture.store.items.first?.isMissing == true)
    }

    @Test("an existing file is not marked missing")
    @MainActor
    func doesNotMarkExistingFile() async throws {
        let fixture = try await makeFixture(writeFile: true)
        defer { fixture.cleanup() }

        let item = try #require(fixture.store.items.first)
        let changed = await fixture.store.confirmMissingFromViewer(item: item)

        #expect(changed == false)
        #expect(fixture.store.items.first?.isMissing == false)
        #expect(fixture.store.count(for: .missing) == 0)
    }

    @Test("an unreachable root is never marked missing")
    @MainActor
    func doesNotMarkWhenRootIsMissing() async throws {
        let fixture = try await makeFixture()
        try FileManager.default.removeItem(at: fixture.folderURL)

        let item = try #require(fixture.store.items.first)
        let changed = await fixture.store.confirmMissingFromViewer(item: item)

        #expect(changed == false)
        #expect(fixture.store.items.first?.isMissing == false)
        #expect(fixture.store.count(for: .missing) == 0)
    }

    @Test("an unregistered file is not marked missing")
    @MainActor
    func doesNotMarkUnregisteredFile() async throws {
        let fixture = try await makeFixture(registerFolder: false)
        defer { fixture.cleanup() }

        let item = try #require(fixture.store.items.first)
        #expect(item.sourceFolderID == nil)
        let changed = await fixture.store.confirmMissingFromViewer(item: item)

        #expect(changed == false)
        #expect(fixture.store.items.first?.isMissing == false)
    }

    @Test("another live file is shown after the representative is marked missing")
    @MainActor
    func fallsBackToAnotherLiveFile() async throws {
        let fixture = try await makeFixture(secondLiveFile: true)
        defer { fixture.cleanup() }

        let first = try #require(fixture.store.items.first)
        #expect(first.sourcePath == fixture.path)
        #expect(first.isMissing == false)

        let changed = await fixture.store.confirmMissingFromViewer(item: first)
        #expect(changed)

        let reloaded = try #require(fixture.store.items.first)
        #expect(reloaded.isMissing == false)
        #expect(reloaded.sourcePath == fixture.secondPath)
        #expect(fixture.store.count(for: .missing) == 0)
    }

    @Test("repeating confirmation for the same path is harmless")
    @MainActor
    func repeatedConfirmationIsIdempotent() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanup() }

        let item = try #require(fixture.store.items.first)
        #expect(await fixture.store.confirmMissingFromViewer(item: item))
        #expect(await fixture.store.confirmMissingFromViewer(item: item) == false)
    }
}

private struct ViewerMissingFixture {
    let directory: URL
    let folderURL: URL
    let path: String
    let secondPath: String
    let store: LibraryStore
    let database: LibraryDatabase

    func cleanup() {
        try? database.pool.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private func makeFixture(
    writeFile: Bool = false,
    parentExists: Bool = true,
    registerFolder: Bool = true,
    secondLiveFile: Bool = false
) async throws -> ViewerMissingFixture {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "madobe-viewer-missing-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let databaseURL = directory.appending(path: "library.sqlite")
    let folderURL = directory.appending(path: "library", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

    let parentURL = parentExists
        ? folderURL.appending(path: "nested", directoryHint: .isDirectory)
        : folderURL.appending(path: "missing-parent", directoryHint: .isDirectory)
    if parentExists {
        try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
    }

    let path = parentURL.appending(path: "a.png").path
    let secondPath = folderURL.appending(path: "b.png").path
    if writeFile {
        try Data("image".utf8).write(to: URL(fileURLWithPath: path))
    }
    if secondLiveFile {
        try Data("image".utf8).write(to: URL(fileURLWithPath: secondPath))
    }

    let database = try LibraryDatabase(url: databaseURL)
    let folderID: Int64?
    if registerFolder {
        let folder = try await database.addFolder(path: folderURL.path)
        folderID = folder.id
    } else {
        folderID = nil
    }

    let imageID = try await insertImage(database, sha256: "viewer-missing-\(UUID().uuidString)")
    _ = try await insertFile(
        database,
        imageID: imageID,
        path: path,
        folderID: folderID
    )
    if secondLiveFile {
        _ = try await insertFile(
            database,
            imageID: imageID,
            path: secondPath,
            folderID: folderID
        )
    }
    try database.pool.close()

    let store = LibraryStore(databaseURL: databaseURL)
    await store.start()

    guard let reopened = store.database else {
        throw TestSupportError.missingRowID
    }

    return ViewerMissingFixture(
        directory: directory,
        folderURL: folderURL,
        path: path,
        secondPath: secondPath,
        store: store,
        database: reopened
    )
}

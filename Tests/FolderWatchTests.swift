import CoreServices
import Foundation
import Testing
@testable import Madobe

@Suite("Folder watch classification")
struct FolderWatchClassifierTests {
    private let root = "/tmp/madobe-watch"

    @Test("image and directory events become scans")
    func classifiesChanges() {
        let changes = FolderWatchClassifier.classify(
            folderPath: root,
            events: [
                event(root + "/a.png", flags: [kFSEventStreamEventFlagItemIsFile, kFSEventStreamEventFlagItemCreated]),
                event(root + "/b.png", flags: [kFSEventStreamEventFlagItemIsFile, kFSEventStreamEventFlagItemModified]),
                event(root + "/nested", flags: [kFSEventStreamEventFlagItemIsDir, kFSEventStreamEventFlagItemCreated]),
            ]
        )

        #expect(changes?.files == [root + "/a.png", root + "/b.png"])
        #expect(changes?.directories == [root + "/nested"])
        #expect(changes?.requiresFullScan == false)
    }

    @Test("removals become missing paths")
    func classifiesRemovals() {
        let changes = FolderWatchClassifier.classify(
            folderPath: root,
            events: [
                event(root + "/a.png", flags: [kFSEventStreamEventFlagItemIsFile, kFSEventStreamEventFlagItemRemoved]),
                event(root + "/nested", flags: [kFSEventStreamEventFlagItemIsDir, kFSEventStreamEventFlagItemRemoved]),
            ]
        )

        #expect(changes?.missingFiles == [root + "/a.png"])
        #expect(changes?.missingDirectories == [root + "/nested"])
    }

    @Test("root and dropped events require a full scan")
    func fullScanFlags() {
        #expect(
            FolderWatchClassifier.classify(
                folderPath: root,
                events: [event(root, flags: [kFSEventStreamEventFlagItemIsDir])]
            )?.requiresFullScan == true
        )
        #expect(
            FolderWatchClassifier.classify(
                folderPath: root,
                events: [event(root + "/a.png", flags: [kFSEventStreamEventFlagMustScanSubDirs])]
            )?.requiresFullScan == true
        )
    }

    @Test("unrelated files are ignored")
    func ignoresUnrelatedFiles() {
        let changes = FolderWatchClassifier.classify(
            folderPath: root,
            events: [
                event(root + "/notes.txt", flags: [kFSEventStreamEventFlagItemIsFile, kFSEventStreamEventFlagItemModified]),
            ]
        )
        #expect(changes == nil)
    }

    @Test("temporary directory is treated as local")
    func localVolume() {
        #expect(FolderWatcher.isLocalPath(FileManager.default.temporaryDirectory.path))
    }

    @Test("too many file events fall back to a full scan")
    func manyFilesRequireFullScan() {
        let events = (0..<201).map { index in
            event(
                root + "/\(index).png",
                flags: [kFSEventStreamEventFlagItemIsFile, kFSEventStreamEventFlagItemCreated]
            )
        }
        #expect(
            FolderWatchClassifier.classify(folderPath: root, events: events)?.requiresFullScan == true
        )
    }

    private func event(_ path: String, flags: [Int]) -> FolderWatchEvent {
        FolderWatchEvent(
            path: path,
            flags: flags.reduce(0) { $0 | FSEventStreamEventFlags($1) }
        )
    }
}

@Suite("Folder watch scheduler")
@MainActor
struct FolderWatchSchedulerTests {
    @Test("debounces and coalesces events")
    func debouncesAndCoalesces() async throws {
        var requests: [FolderChangeSet] = []
        let scheduler = FolderWatchScheduler(
            debounce: .milliseconds(30),
            maxWait: .milliseconds(200),
            fullScanCooldown: .milliseconds(100)
        ) { _, change in
            requests.append(change)
        }

        scheduler.noteEvents(
            folderID: 1,
            folderPath: "/tmp/madobe-watch",
            events: [
                FolderWatchEvent(
                    path: "/tmp/madobe-watch/a.png",
                    flags: FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile)
                        | FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)
                ),
                FolderWatchEvent(
                    path: "/tmp/madobe-watch/b.png",
                    flags: FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile)
                        | FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)
                ),
            ]
        )

        try await Task.sleep(for: .milliseconds(70))
        #expect(requests.count == 1)
        #expect(requests.first?.files.count == 2)
    }

    @Test("full scans wait for the cooldown without losing changes")
    func fullScanCooldownRetainsChanges() async throws {
        var requests: [FolderChangeSet] = []
        let scheduler = FolderWatchScheduler(
            debounce: .milliseconds(20),
            maxWait: .milliseconds(200),
            fullScanCooldown: .milliseconds(100)
        ) { _, change in
            requests.append(change)
        }

        let fullEvent = FolderWatchEvent(
            path: "/tmp/madobe-watch",
            flags: FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
        )

        scheduler.noteEvents(
            folderID: 1,
            folderPath: "/tmp/madobe-watch",
            events: [fullEvent]
        )
        try await Task.sleep(for: .milliseconds(50))
        #expect(requests.count == 1)

        scheduler.noteEvents(
            folderID: 1,
            folderPath: "/tmp/madobe-watch",
            events: [fullEvent]
        )
        try await Task.sleep(for: .milliseconds(50))
        #expect(requests.count == 1)

        try await Task.sleep(for: .milliseconds(100))
        #expect(requests.count == 2)
    }
}

@Suite("Partial scans")
struct PartialScanTests {
    @Test("file scope updates one file without touching the rest")
    func fileScope() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "partial-files")
        let firstURL = folderURL.appending(path: "a.png")
        try TestImageFactory.writePNG(at: firstURL)
        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let secondURL = folderURL.appending(path: "b.png")
        try TestImageFactory.writePNG(at: secondURL, red: 0.9)

        let coordinator = ScanCoordinator(database: temporary.database)
        var summary: ScanSummary?
        for try await event in coordinator.scan(folder: folder, scope: .files([secondURL.path])) {
            if case .completed(let completed) = event {
                summary = completed
            }
        }

        #expect(summary?.filesSeen == 1)
        let items = try await temporary.database.fetchItems(filter: .all)
        #expect(items.count == 2)
    }

    @Test("directory scope scans only that subtree")
    func directoryScope() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "partial-dir")
        let nested = folderURL.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try TestImageFactory.writePNG(at: folderURL.appending(path: "outside.png"))
        let insideURL = nested.appending(path: "inside.png")
        try TestImageFactory.writePNG(at: insideURL, red: 0.8)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        let coordinator = ScanCoordinator(database: temporary.database)
        var summary: ScanSummary?
        for try await event in coordinator.scan(folder: folder, scope: .directory(nested.path)) {
            if case .completed(let completed) = event {
                summary = completed
            }
        }

        #expect(summary?.filesSeen == 1)
        let items = try await temporary.database.fetchItems(filter: .all)
        #expect(items.count == 1)
        #expect(items.first?.sourcePath == insideURL.path)
    }

    @Test("missing paths are marked explicitly")
    func missingPaths() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "partial-missing")
        let fileURL = folderURL.appending(path: "a.png")
        try TestImageFactory.writePNG(at: fileURL)
        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let changed = try await temporary.database.markPathsMissing([fileURL.path])
        #expect(changed == 1)
        #expect(try await temporary.database.fetchItems(filter: .missing).count == 1)
    }
}

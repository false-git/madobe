import Foundation
import Testing
@testable import Madobe

@Suite("Scanner")
struct ScannerTests {
    @Test("bulk walker matches the enumerator fallback")
    func bulkWalkerMatchesEnumerator() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-bulk-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try TestImageFactory.writePNG(at: directory.appending(path: "a.png"), red: 0.1)
        try TestImageFactory.writePNG(at: directory.appending(path: "b.png"), red: 0.2)
        try TestImageFactory.writePNG(at: directory.appending(path: ".hidden.png"), red: 0.3)
        try Data("notes".utf8).write(to: directory.appending(path: "notes.txt"))

        let nested = directory.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try TestImageFactory.writePNG(at: nested.appending(path: "c.png"), red: 0.4)

        guard BulkDirectoryWalker.isSupported(at: directory) else {
            return
        }

        let bulk = try await collectFiles(from: BulkDirectoryWalker().walk(folder: directory))
        let fallback = try await collectFiles(from: EnumeratorWalker().walk(folder: directory))

        #expect(bulk.paths == fallback.paths)
        #expect(bulk.summary.filesSeen == 3)
        #expect(bulk.summary.completed == true)
        #expect(bulk.summary.errorCount == 0)
    }

    private func collectFiles(
        from stream: AsyncThrowingStream<FolderWalkEvent, Error>
    ) async throws -> (paths: Set<String>, summary: FolderWalkSummary) {
        var paths = Set<String>()
        var summary: FolderWalkSummary?
        for try await event in stream {
            switch event {
            case .file(let file):
                paths.insert(file.path)
            case .completed(let completed):
                summary = completed
            }
        }
        return (paths, try #require(summary))
    }

    @Test("hashes known content and reports its stat")
    func hashesKnownContent() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-hash-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appending(path: "abc.txt")
        try Data("abc".utf8).write(to: url)

        let expected = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        #expect(ContentHasher.sha256(of: Data("abc".utf8)) == expected)

        let hash = try ContentHasher.hash(url: url)
        #expect(hash.sha256 == expected)
        #expect(hash.stat.size == 3)
    }

    @Test("reads dimensions and applies EXIF orientation")
    func readsImageProperties() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-properties-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let jpegURL = directory.appending(path: "rotated.jpg")
        try TestImageFactory.writeJPEG(at: jpegURL, width: 6, height: 4, orientation: 6)

        let jpeg = try #require(ImagePropertiesReader.read(url: jpegURL))
        #expect(jpeg.width == 4)
        #expect(jpeg.height == 6)
        #expect(jpeg.format == "jpeg")

        let pngURL = directory.appending(path: "plain.png")
        try TestImageFactory.writePNG(at: pngURL, width: 3, height: 5)
        let png = try #require(ImagePropertiesReader.read(url: pngURL))
        #expect(png.width == 3)
        #expect(png.height == 5)
        #expect(png.format == "png")
    }

    @Test("walks recursively and skips hidden and unsupported files")
    func walksFolder() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-walk-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try TestImageFactory.writePNG(at: directory.appending(path: "a.png"), red: 0.1)
        try TestImageFactory.writePNG(at: directory.appending(path: "b.png"), red: 0.2)
        try TestImageFactory.writePNG(at: directory.appending(path: ".hidden.png"), red: 0.3)
        try Data("notes".utf8).write(to: directory.appending(path: "notes.txt"))

        let nested = directory.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try TestImageFactory.writePNG(at: nested.appending(path: "c.png"), red: 0.4)

        var files: [ScannedFile] = []
        var summary: FolderWalkSummary?

        for try await event in FolderWalker().walk(folder: directory) {
            switch event {
            case .file(let file):
                files.append(file)
            case .completed(let completed):
                summary = completed
            }
        }

        #expect(files.count == 3)
        #expect(Set(files.map(\.fileName)) == Set(["a.png", "b.png", "c.png"]))
        #expect(summary?.filesSeen == 3)
        #expect(summary?.completed == true)
        #expect(summary?.errorCount == 0)
    }

    @Test("registers unique images, duplicates content, and skips broken images")
    func initialRegistration() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let aURL = folderURL.appending(path: "a.png")
        let copyURL = folderURL.appending(path: "a-copy.png")

        try TestImageFactory.writePNG(at: aURL, red: 0.1)
        try TestImageFactory.writePNG(at: folderURL.appending(path: "b.png"), red: 0.2)
        try TestImageFactory.writePNG(at: folderURL.appending(path: "c.png"), red: 0.3)
        try FileManager.default.copyItem(at: aURL, to: copyURL)
        try Data("not an image".utf8).write(to: folderURL.appending(path: "broken.png"))
        try Data("notes".utf8).write(to: folderURL.appending(path: "notes.txt"))

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        let summary = try await scan(folder: folder, database: temporary.database)

        #expect(summary.filesSeen == 5)
        #expect(summary.filesHashed == 4)
        #expect(summary.insertedImages == 3)
        #expect(summary.insertedFiles == 4)
        #expect(summary.duplicateContents == 1)
        #expect(summary.unchangedFiles == 0)
        #expect(summary.errorCount == 1)
        #expect(summary.cancelled == false)

        let items = try await temporary.database.fetchItems(filter: .all)
        #expect(items.count == 3)

        let fileCount = try await temporary.database.pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM image_files") ?? 0
        }
        #expect(fileCount == 4)
    }

    @Test("skipping existing paths makes a second scan non-destructive")
    func secondScanSkipsExistingPaths() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        try TestImageFactory.writePNG(at: folderURL.appending(path: "a.png"), red: 0.1)
        try TestImageFactory.writePNG(at: folderURL.appending(path: "b.png"), red: 0.2)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scan(folder: folder, database: temporary.database)

        let second = try await scan(folder: folder, database: temporary.database)
        #expect(second.filesSeen == 2)
        #expect(second.filesHashed == 0)
        #expect(second.unchangedFiles == 2)
        #expect(second.insertedImages == 0)
        #expect(second.insertedFiles == 0)

        let imageCount = try await temporary.database.pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM images") ?? 0
        }
        #expect(imageCount == 2)
    }

    @Test("stores decomposed filenames in NFC form")
    func normalizesFileName() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let decomposedName = "が.png".decomposedStringWithCanonicalMapping
        let fileURL = folderURL.appending(path: decomposedName)
        try TestImageFactory.writePNG(at: fileURL, red: 0.7)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scan(folder: folder, database: temporary.database)

        let items = try await temporary.database.fetchItems(filter: .all)
        let item = try #require(items.first)
        let expected = PathNormalizer.filePath(fileURL)
        #expect(item.sourcePath == expected)
        #expect(item.sourcePath == item.sourcePath?.precomposedStringWithCanonicalMapping)
    }

    @Test("sort keys order numbers naturally")
    func sortsNumerically() {
        let img2 = SortKey.make(from: "/tmp/img2.png")
        let img10 = SortKey.make(from: "/tmp/img10.png")
        #expect(img2 < img10)
    }

    @Test("reports an unavailable folder")
    func reportsUnavailableFolder() async throws {
        let missingPath = FileManager.default.temporaryDirectory
            .appending(path: "madobe-missing-\(UUID().uuidString)", directoryHint: .isDirectory)
            .path
        let folder = FolderRecord(
            id: 1,
            path: missingPath,
            label: nil,
            addedAt: "2026-01-01T00:00:00.000Z",
            lastScannedAt: nil,
            lastScanError: nil
        )
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }
        let coordinator = ScanCoordinator(database: temporary.database)

        do {
            for try await _ in coordinator.scan(folder: folder) {}
            Issue.record("走査がエラーになりませんでした")
        } catch let error as FolderWalkerError {
            if case .folderUnavailable = error {
                // expected
            } else {
                Issue.record("想定外のエラー: \(error)")
            }
        } catch {
            Issue.record("想定外のエラー: \(error)")
        }
    }

    private func scan(folder: FolderRecord, database: LibraryDatabase) async throws -> ScanSummary {
        var summary: ScanSummary?
        for try await event in ScanCoordinator(database: database).scan(folder: folder) {
            if case .completed(let completed) = event {
                summary = completed
            }
        }
        return try #require(summary)
    }
}

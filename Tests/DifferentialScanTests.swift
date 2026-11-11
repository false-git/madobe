import Foundation
import Testing
@testable import Madobe

@Suite("Differential scanning")
struct DifferentialScanTests {
    @Test("unchanged files take the fast path and are not hashed")
    func unchangedFilesAreNotHashed() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        try makeImages(in: folderURL, count: 3)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        let first = try await scanFolder(folder, database: temporary.database)
        #expect(first.filesHashed == 3)

        let second = try await scanFolder(folder, database: temporary.database)
        #expect(second.filesSeen == 3)
        #expect(second.filesHashed == 0)
        #expect(second.unchangedFiles == 3)
        #expect(second.updatedFiles == 0)
        #expect(second.insertedImages == 0)
        #expect(second.insertedFiles == 0)

        let imageCount = try await countRows(temporary.database, table: "images")
        let fileCount = try await countRows(temporary.database, table: "image_files")
        #expect(imageCount == 3)
        #expect(fileCount == 3)
    }

    @Test("mtime-only changes update metadata without adding an image")
    func metadataOnlyChange() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let fileURL = folderURL.appending(path: "a.png")
        try TestImageFactory.writePNG(at: fileURL, red: 0.1)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let itemOptional = try await firstItem(temporary.database)
        let item = try #require(itemOptional)
        try await setRating(temporary.database, imageID: item.imageID, rating: 5)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: fileURL.path
        )

        let summary = try await scanFolder(folder, database: temporary.database)
        #expect(summary.filesHashed == 1)
        #expect(summary.updatedFiles == 1)
        #expect(summary.relinkedFiles == 0)
        #expect(summary.insertedImages == 0)

        let imageCount = try await countRows(temporary.database, table: "images")
        let rating = try await fetchRating(temporary.database, imageID: item.imageID)
        #expect(imageCount == 1)
        #expect(rating == 5)
    }

    @Test("content changes create a new image and keep the old rating")
    func contentChange() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let fileURL = folderURL.appending(path: "a.png")
        let backupURL = temporary.directory.appending(path: "original.png")
        try TestImageFactory.writePNG(at: fileURL, red: 0.1)
        try FileManager.default.copyItem(at: fileURL, to: backupURL)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let oldItemOptional = try await firstItem(temporary.database)
        let oldItem = try #require(oldItemOptional)
        try await setRating(temporary.database, imageID: oldItem.imageID, rating: 5)
        let tagID = try await insertTag(temporary.database, name: "portrait")
        try await attachTag(temporary.database, imageID: oldItem.imageID, tagID: tagID)

        try TestImageFactory.writePNG(at: fileURL, red: 0.9)

        let summary = try await scanFolder(folder, database: temporary.database)
        #expect(summary.filesHashed == 1)
        #expect(summary.updatedFiles == 1)
        #expect(summary.relinkedFiles == 1)
        #expect(summary.insertedImages == 1)

        let imageCount = try await countRows(temporary.database, table: "images")
        let fileCount = try await countRows(temporary.database, table: "image_files")
        #expect(imageCount == 2)
        #expect(fileCount == 1)

        let items = try await temporary.database.fetchItems(filter: .all)
        let old = try #require(items.first(where: { $0.imageID == oldItem.imageID }))
        #expect(old.sourcePath == nil)
        #expect(old.isMissing == true)

        let oldRating = try await fetchRating(temporary.database, imageID: oldItem.imageID)
        let oldTags = try await fetchTagNames(temporary.database, imageID: oldItem.imageID)
        #expect(oldRating == 5)
        #expect(oldTags == ["portrait"])

        let new = try #require(items.first(where: { $0.imageID != oldItem.imageID }))
        #expect(new.sourcePath == PathNormalizer.filePath(fileURL))
        #expect(new.lastSeenPath == nil)
        let newRating = try await fetchRating(temporary.database, imageID: new.imageID)
        #expect(newRating == 0)

        #expect(old.lastSeenPath == PathNormalizer.filePath(fileURL))

        let restoredURL = folderURL.appending(path: "restored.png")
        try FileManager.default.copyItem(at: backupURL, to: restoredURL)
        _ = try await scanFolder(folder, database: temporary.database)

        let restoredItems = try await temporary.database.fetchItems(filter: .all)
        let restoredOld = try #require(
            restoredItems.first(where: { $0.imageID == oldItem.imageID })
        )
        #expect(restoredOld.sourcePath == PathNormalizer.filePath(restoredURL))
        #expect(restoredOld.lastSeenPath == nil)
    }

    @Test("an image with another live row does not record a last seen path")
    func contentChangeWithAnotherLiveRow() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let fileURL = folderURL.appending(path: "a.png")
        let copyURL = folderURL.appending(path: "b.png")
        try TestImageFactory.writePNG(at: fileURL, red: 0.1)
        try FileManager.default.copyItem(at: fileURL, to: copyURL)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let oldItem = try #require(try await firstItem(temporary.database))
        try TestImageFactory.writePNG(at: fileURL, red: 0.9)
        _ = try await scanFolder(folder, database: temporary.database)

        let items = try await temporary.database.fetchItems(filter: .all)
        let old = try #require(items.first(where: { $0.imageID == oldItem.imageID }))
        #expect(old.sourcePath == PathNormalizer.filePath(copyURL))
        #expect(old.lastSeenPath == nil)
    }

    @Test("renaming a file preserves the image and its metadata")
    func moveWithinFolder() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let oldURL = folderURL.appending(path: "a.png")
        let newURL = folderURL.appending(path: "renamed.png")
        try TestImageFactory.writePNG(at: oldURL, red: 0.1)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let itemOptional = try await firstItem(temporary.database)
        let item = try #require(itemOptional)
        try await setRating(temporary.database, imageID: item.imageID, rating: 5)
        try await setFavorite(temporary.database, imageID: item.imageID, isFavorite: true)
        let tagID = try await insertTag(temporary.database, name: "portrait")
        try await attachTag(temporary.database, imageID: item.imageID, tagID: tagID)

        try FileManager.default.moveItem(at: oldURL, to: newURL)

        let summary = try await scanFolder(folder, database: temporary.database)
        #expect(summary.movedFiles == 1)
        #expect(summary.insertedImages == 0)

        let imageCount = try await countRows(temporary.database, table: "images")
        let fileCount = try await countRows(temporary.database, table: "image_files")
        #expect(imageCount == 1)
        #expect(fileCount == 1)

        let items = try await temporary.database.fetchItems(filter: .all)
        let movedItem = try #require(items.first)
        #expect(movedItem.imageID == item.imageID)
        #expect(movedItem.sourcePath == PathNormalizer.filePath(newURL))
        #expect(movedItem.isMissing == false)

        let rating = try await fetchRating(temporary.database, imageID: item.imageID)
        let favorite = try await fetchFavorite(temporary.database, imageID: item.imageID)
        let tags = try await fetchTagNames(temporary.database, imageID: item.imageID)
        #expect(rating == 5)
        #expect(favorite == true)
        #expect(tags == ["portrait"])
    }

    @Test("copying a file adds a second file to the same image")
    func copyDoesNotCreateImage() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let originalURL = folderURL.appending(path: "a.png")
        let copyURL = folderURL.appending(path: "a-copy.png")
        try TestImageFactory.writePNG(at: originalURL, red: 0.1)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)
        try FileManager.default.copyItem(at: originalURL, to: copyURL)

        let summary = try await scanFolder(folder, database: temporary.database)
        #expect(summary.movedFiles == 0)
        #expect(summary.insertedImages == 0)
        #expect(summary.insertedFiles == 1)
        #expect(summary.duplicateContents == 1)

        let imageCount = try await countRows(temporary.database, table: "images")
        let fileCount = try await countRows(temporary.database, table: "image_files")
        #expect(imageCount == 1)
        #expect(fileCount == 2)
    }

    @Test("deleting and restoring a file toggles missing")
    func deleteAndRestore() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let fileURL = folderURL.appending(path: "a.png")
        let backupURL = temporary.directory.appending(path: "backup.png")
        try TestImageFactory.writePNG(at: fileURL, red: 0.1)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)
        try FileManager.default.copyItem(at: fileURL, to: backupURL)

        try FileManager.default.removeItem(at: fileURL)
        let deleted = try await scanFolder(folder, database: temporary.database)
        #expect(deleted.missingFiles == 1)
        let missingAfterDelete = try await temporary.database.fetchItems(filter: .missing)
        #expect(missingAfterDelete.count == 1)

        try FileManager.default.copyItem(at: backupURL, to: fileURL)
        _ = try await scanFolder(folder, database: temporary.database)
        let missingAfterRestore = try await temporary.database.fetchItems(filter: .missing)
        #expect(missingAfterRestore.isEmpty)

        let fileCount = try await countRows(temporary.database, table: "image_files")
        #expect(fileCount == 1)
    }

    @Test("large missing ratios are held back unless forced")
    func massMissingSafetyValve() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let backupURL = temporary.directory.appending(path: "backup", directoryHint: .isDirectory)
        let fileURLs = try makeImages(in: folderURL, count: 50)
        try FileManager.default.copyItem(at: folderURL, to: backupURL)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        for url in fileURLs.prefix(24) {
            try FileManager.default.removeItem(at: url)
        }
        let belowThreshold = try await scanFolder(folder, database: temporary.database)
        #expect(belowThreshold.missingSkippedForSafety == false)
        #expect(belowThreshold.missingFiles == 24)

        for url in fileURLs.prefix(24) {
            let restored = backupURL.appending(path: url.lastPathComponent)
            try FileManager.default.copyItem(at: restored, to: url)
        }
        _ = try await scanFolder(folder, database: temporary.database)

        for url in fileURLs.prefix(25) {
            try FileManager.default.removeItem(at: url)
        }
        let atThreshold = try await scanFolder(folder, database: temporary.database)
        #expect(atThreshold.missingSkippedForSafety == true)
        #expect(atThreshold.missingFiles == 0)

        let missingBeforeForce = try await temporary.database.fetchItems(filter: .missing)
        #expect(missingBeforeForce.isEmpty)

        let forced = try await scanFolder(
            folder,
            database: temporary.database,
            allowsMassMissing: true
        )
        #expect(forced.missingFiles == 25)
        let missingAfterForce = try await temporary.database.fetchItems(filter: .missing)
        #expect(missingAfterForce.count == 25)
    }

    @Test("an unavailable folder does not mark existing files missing")
    func unavailableFolderDoesNotMarkMissing() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        try TestImageFactory.writePNG(at: folderURL.appending(path: "a.png"), red: 0.1)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let movedURL = temporary.directory.appending(path: "moved", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folderURL, to: movedURL)

        do {
            _ = try await scanFolder(folder, database: temporary.database)
            Issue.record("未到達フォルダの走査がエラーになりませんでした")
        } catch let error as FolderWalkerError {
            if case .folderUnavailable = error {
                // expected
            } else {
                Issue.record("想定外のエラー: \(error)")
            }
        } catch {
            Issue.record("想定外のエラー: \(error)")
        }

        let missing = try await temporary.database.fetchItems(filter: .missing)
        #expect(missing.isEmpty)
    }

    @Test("a cross-folder move is coalesced by the final pass")
    func crossFolderMove() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderAURL = try makeFolder(temporary, name: "folder-a")
        let folderBURL = try makeFolder(temporary, name: "folder-b")
        let oldURL = folderAURL.appending(path: "a.png")
        let newURL = folderBURL.appending(path: "b.png")
        try TestImageFactory.writePNG(at: oldURL, red: 0.1)

        let folderA = try await temporary.database.addFolder(path: folderAURL.path)
        let folderB = try await temporary.database.addFolder(path: folderBURL.path)
        _ = try await scanFolder(folderA, database: temporary.database)

        let itemOptional = try await firstItem(temporary.database)
        let item = try #require(itemOptional)
        try await setRating(temporary.database, imageID: item.imageID, rating: 5)

        try FileManager.default.moveItem(at: oldURL, to: newURL)

        // Bを先に走査すると、Aの旧パスはまだliveなので統合されない。
        let scanB = try await scanFolder(folderB, database: temporary.database)
        let scanA = try await scanFolder(folderA, database: temporary.database)
        #expect(scanA.missingFiles == 1)
        #expect(scanB.movedFiles == 0)

        let moved = try await temporary.database.coalesceMoves(newFileIDs: scanB.newFileIDs)
        #expect(moved == 1)

        let fileCount = try await countRows(temporary.database, table: "image_files")
        #expect(fileCount == 1)

        let items = try await temporary.database.fetchItems(filter: .all)
        let movedItem = try #require(items.first)
        #expect(movedItem.imageID == item.imageID)
        #expect(movedItem.sourcePath == PathNormalizer.filePath(newURL))

        let rating = try await fetchRating(temporary.database, imageID: item.imageID)
        #expect(rating == 5)
    }

    @Test("cancelling a scan does not mark missing files")
    func cancellationDoesNotMarkMissing() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "library")
        let keepURL = folderURL.appending(path: "keep.png")
        let deleteURL = folderURL.appending(path: "delete.png")
        try TestImageFactory.writePNG(at: keepURL, red: 0.1)
        try TestImageFactory.writePNG(at: deleteURL, red: 0.2)

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)
        try FileManager.default.removeItem(at: deleteURL)

        let keepFile = try scannedFile(at: keepURL)
        let provider: ScanCoordinator.WalkProvider = { _ in
            AsyncThrowingStream { continuation in
                let task = Task {
                    continuation.yield(.file(keepFile))
                    do {
                        try await Task.sleep(for: .seconds(30))
                        continuation.yield(.completed(FolderWalkSummary(
                            filesSeen: 1,
                            errorCount: 0,
                            completed: true,
                            duration: .zero
                        )))
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }

        do {
            let stream = ScanCoordinator(
                database: temporary.database,
                walkProvider: provider
            ).scan(folder: folder)

            for try await event in stream {
                if case .progress = event {
                    break
                }
            }
        }

        try await Task.sleep(for: .milliseconds(200))

        let missing = try await temporary.database.fetchItems(filter: .missing)
        #expect(missing.isEmpty)
        let fileCount = try await countRows(temporary.database, table: "image_files")
        #expect(fileCount == 2)
    }

    private func scannedFile(at url: URL) throws -> ScannedFile {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let path = PathNormalizer.filePath(url)
        return ScannedFile(
            url: url,
            path: path,
            fileName: url.lastPathComponent.precomposedStringWithCanonicalMapping,
            size: Int64(values.fileSize ?? 0),
            mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
            sortKey: SortKey.make(from: path)
        )
    }

    private func firstItem(_ database: LibraryDatabase) async throws -> LibraryItem? {
        try await database.fetchItems(filter: .all).first
    }

    @discardableResult
    private func makeImages(in folder: URL, count: Int) throws -> [URL] {
        var urls: [URL] = []
        for index in 0..<count {
            let url = folder.appending(path: String(format: "img%04d.png", index))
            let red = CGFloat(index % 100) / 100.0
            let green = CGFloat((index / 100) % 100) / 100.0
            try TestImageFactory.writePNG(at: url, red: red, green: green, blue: 0.2)
            urls.append(url)
        }
        return urls
    }
}

import Foundation
import GRDB
import Testing
@testable import Madobe

@Suite("Missing purge")
struct MissingPurgeTests {
    @Test("planner keeps confirmed absences and excludes present or unreachable paths")
    func plannerClassifiesCandidates() async throws {
        let directory = try makeTemporaryDirectory(prefix: "madobe-purge-plan")
        defer { try? FileManager.default.removeItem(at: directory) }

        let root = directory.appending(path: "root", directoryHint: .isDirectory)
        let parent = root.appending(path: "parent", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let presentPath = parent.appending(path: "present.png").path
        let absentPath = parent.appending(path: "absent.png").path
        let parentMissingPath = root.appending(path: "gone/absent.png").path
        let unregisteredMissingPath = directory.appending(path: "unregistered/absent.png").path
        let missingVolumePath = "/Volumes/__madobe_missing_volume__/absent.png"
        let missingRootPath = directory.appending(path: "missing-root/absent.png").path
        try Data("image".utf8).write(to: URL(fileURLWithPath: presentPath))

        let candidates = [
            MissingPurgeCandidate(
                imageID: 1,
                sha256: "present",
                files: [MissingPurgeCandidateFile(path: presentPath, folderID: 1)]
            ),
            MissingPurgeCandidate(
                imageID: 2,
                sha256: "absent",
                files: [MissingPurgeCandidateFile(path: absentPath, folderID: 1)]
            ),
            MissingPurgeCandidate(
                imageID: 3,
                sha256: "parent-missing",
                files: [MissingPurgeCandidateFile(path: parentMissingPath, folderID: 1)]
            ),
            MissingPurgeCandidate(
                imageID: 4,
                sha256: "unregistered-local",
                files: [MissingPurgeCandidateFile(path: unregisteredMissingPath, folderID: nil)]
            ),
            MissingPurgeCandidate(
                imageID: 5,
                sha256: "missing-root",
                files: [MissingPurgeCandidateFile(path: missingRootPath, folderID: 2)]
            ),
            MissingPurgeCandidate(imageID: 6, sha256: "no-file", files: []),
            MissingPurgeCandidate(
                imageID: 7,
                sha256: "present-and-unreachable",
                files: [
                    MissingPurgeCandidateFile(path: presentPath, folderID: 1),
                    MissingPurgeCandidateFile(path: unregisteredMissingPath, folderID: nil),
                ]
            ),
            MissingPurgeCandidate(
                imageID: 8,
                sha256: "unregistered-missing-volume",
                files: [MissingPurgeCandidateFile(path: missingVolumePath, folderID: nil)]
            ),
        ]

        let plan = await MissingPurgePlanner.plan(
            candidates: candidates,
            folderPaths: [
                1: root.path,
                2: directory.appending(path: "missing-root", directoryHint: .isDirectory).path,
            ]
        )

        #expect(plan.targets.map(\.imageID) == [2, 3, 4, 6])
        #expect(plan.presentPaths == [presentPath, presentPath])
        #expect(plan.excludedPresent == 2)
        #expect(plan.excludedUnreachable == 2)
        #expect(plan.candidateCount == candidates.count)
    }

    @Test("candidate query excludes images with live files")
    func fetchesCandidates() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let liveImage = try await insertImage(temporary.database, sha256: "purge-live")
        _ = try await insertFile(
            temporary.database,
            imageID: liveImage,
            path: "/tmp/madobe-purge/live.png"
        )
        let missingImage = try await insertImage(temporary.database, sha256: "purge-missing")
        _ = try await insertFile(
            temporary.database,
            imageID: missingImage,
            path: "/tmp/madobe-purge/missing.png",
            isMissing: true
        )
        let noFileImage = try await insertImage(temporary.database, sha256: "purge-no-file")

        let candidates = try await temporary.database.fetchMissingPurgeCandidates()
        #expect(candidates.map(\.imageID) == [missingImage, noFileImage])
        #expect(candidates[0].files.map(\.path) == ["/tmp/madobe-purge/missing.png"])
        #expect(candidates[1].files.isEmpty)
    }

    @Test("purge deletes targets, compacts collection positions, and clears FTS")
    func purgesTargets() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let targetImage = try await insertImage(temporary.database, sha256: "purge-target")
        let targetFile = try await insertFile(
            temporary.database,
            imageID: targetImage,
            path: "/tmp/madobe-purge/target.png",
            isMissing: true
        )
        let zeroFileImage = try await insertImage(temporary.database, sha256: "purge-zero")
        let liveImage = try await insertImage(temporary.database, sha256: "purge-keep")

        try await temporary.database.pool.write { db in
            try db.execute(
                sql: "UPDATE images SET prompt = 'purgeword target' WHERE id = ?",
                arguments: [targetImage]
            )
            try db.execute(
                sql: "UPDATE images SET prompt = 'purgeword keep' WHERE id = ?",
                arguments: [liveImage]
            )
        }

        let tag = try await temporary.database.addTag(name: "purge-tag")
        let tagID = try #require(tag.id)
        try await temporary.database.attachTag(imageID: targetImage, tagID: tagID)

        let collection = try await temporary.database.createCollection(name: "purge-collection")
        let collectionID = try #require(collection.id)
        _ = try await temporary.database.addImages(
            [targetImage, liveImage],
            toCollection: collectionID
        )

        let result = try await temporary.database.purgeMissingImages([
            MissingPurgeTarget(imageID: targetImage, sha256: "purge-target"),
            MissingPurgeTarget(imageID: zeroFileImage, sha256: "purge-zero"),
        ])

        #expect(result.deletedImages == 2)
        #expect(result.deletedFiles == 1)
        #expect(result.affectedCollectionIDs == [collectionID])
        #expect(result.sha256Values == ["purge-target", "purge-zero"])

        #expect(try await countRows(temporary.database, table: "images") == 1)
        #expect(try await countRows(temporary.database, table: "image_files") == 0)
        #expect(try await countRows(temporary.database, table: "image_tags") == 0)
        #expect(try await countRows(temporary.database, table: "collection_items") == 1)

        let positions = try await temporary.database.pool.read { db in
            try Int.fetchAll(
                db,
                sql: "SELECT position FROM collection_items WHERE collection_id = ?",
                arguments: [collectionID]
            )
        }
        #expect(positions == [0])

        let ftsCount = try await temporary.database.pool.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM images_fts WHERE images_fts MATCH 'purgeword'"
            ) ?? 0
        }
        #expect(ftsCount == 1)

        let second = try await temporary.database.purgeMissingImages([
            MissingPurgeTarget(imageID: targetImage, sha256: "purge-target"),
        ])
        #expect(second.deletedImages == 0)
        #expect(second.deletedFiles == 0)

        _ = targetFile
    }

    @Test("purge skips a target that gained a live file")
    func skipsLiveTarget() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "purge-raced")
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: "/tmp/madobe-purge/raced.png"
        )

        let result = try await temporary.database.purgeMissingImages([
            MissingPurgeTarget(imageID: imageID, sha256: "purge-raced"),
        ])

        #expect(result.deletedImages == 0)
        #expect(try await countRows(temporary.database, table: "images") == 1)
    }

    @Test("marking paths present clears missing")
    func marksPathsPresent() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "purge-present")
        let fileID = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: "/tmp/madobe-purge/present.png",
            isMissing: true
        )

        let changed = try await temporary.database.markPathsPresent([
            "/tmp/madobe-purge/present.png",
        ])
        #expect(changed == 1)

        let isMissing = try await temporary.database.pool.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT is_missing FROM image_files WHERE id = ?",
                arguments: [fileID]
            )
        }
        #expect(isMissing == 0)
    }

    @Test("thumbnail removal deletes every size and leaves other hashes")
    func removesThumbnailSizes() async throws {
        let directory = try makeTemporaryDirectory(prefix: "madobe-purge-thumbs")
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = ThumbnailDiskCache(cacheRootURL: directory)
        let target = "abcdef0123456789"
        let other = "1234567890abcdef"
        for size in ThumbnailSize.allCases {
            await cache.store(Data("target".utf8), sha256: target, size: size)
            await cache.store(Data("other".utf8), sha256: other, size: size)
        }

        await cache.remove(sha256: target)

        for size in ThumbnailSize.allCases {
            #expect(await cache.data(for: target, size: size) == nil)
            #expect(await cache.data(for: other, size: size) != nil)
        }
    }
}

private func makeTemporaryDirectory(prefix: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

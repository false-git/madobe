import Foundation
import Testing
@testable import Madobe

@Suite("Library database queries")
struct LibraryDatabaseTests {
    @Test("uses a live file as the representative file")
    func choosesLiveRepresentativeFile() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "folder-a")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "representative")

        let missingPath = folderURL.appending(path: "a-missing.png").path
        let livePath = folderURL.appending(path: "b-live.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: missingPath,
            folderID: folderID,
            isMissing: true
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: livePath,
            folderID: folderID
        )

        let items = try await temporary.database.fetchItems(filter: .all)
        #expect(items.count == 1)
        #expect(items[0].sourcePath == livePath)
        #expect(items[0].sourceFileName == "b-live.png")
        #expect(items[0].sourceFolderID == folderID)
        #expect(items[0].isMissing == false)
        #expect(items[0].liveFileCount == 1)
    }

    @Test("reports images with only missing files as missing")
    func reportsMissingImages() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "folder-a")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)

        let missingImageID = try await insertImage(temporary.database, sha256: "missing-file")
        let missingPath = folderURL.appending(path: "missing.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: missingImageID,
            path: missingPath,
            folderID: folderID,
            isMissing: true
        )

        let noFileImageID = try await insertImage(temporary.database, sha256: "no-file")
        _ = noFileImageID

        let missingItems = try await temporary.database.fetchItems(filter: .missing)
        #expect(Set(missingItems.map(\.sha256)) == Set(["missing-file", "no-file"]))

        let byHash = Dictionary(uniqueKeysWithValues: missingItems.map { ($0.sha256, $0) })
        #expect(byHash["missing-file"]?.sourcePath == missingPath)
        #expect(byHash["missing-file"]?.isMissing == true)
        #expect(byHash["no-file"]?.sourcePath == nil)
        #expect(byHash["no-file"]?.isMissing == true)
    }

    @Test("filters and counts return matching images")
    func filtersAndCounts() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderAURL = try makeFolder(temporary, name: "folder-a")
        let folderBURL = try makeFolder(temporary, name: "folder-b")
        let folderAID = try await insertFolder(temporary.database, path: folderAURL.path)
        let folderBID = try await insertFolder(temporary.database, path: folderBURL.path)

        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let favoriteAddedAt = ISO8601Timestamp.string(
            from: referenceDate.addingTimeInterval(-3 * 3600)
        )
        let regularAddedAt = ISO8601Timestamp.string(
            from: referenceDate.addingTimeInterval(-2 * 3600)
        )
        let missingAddedAt = ISO8601Timestamp.string(
            from: referenceDate.addingTimeInterval(-1 * 3600)
        )
        let regularViewedAt = ISO8601Timestamp.string(
            from: referenceDate.addingTimeInterval(-30 * 60)
        )

        let favoriteID = try await insertImage(
            temporary.database,
            sha256: "favorite",
            rating: 5,
            isFavorite: true,
            addedAt: favoriteAddedAt
        )
        _ = try await insertFile(
            temporary.database,
            imageID: favoriteID,
            path: folderAURL.appending(path: "favorite.png").path,
            folderID: folderAID
        )

        let regularID = try await insertImage(
            temporary.database,
            sha256: "regular",
            rating: 2,
            addedAt: regularAddedAt,
            lastViewedAt: regularViewedAt
        )
        _ = try await insertFile(
            temporary.database,
            imageID: regularID,
            path: folderBURL.appending(path: "regular.png").path,
            folderID: folderBID
        )

        let missingID = try await insertImage(
            temporary.database,
            sha256: "missing",
            rating: 0,
            addedAt: missingAddedAt
        )
        _ = try await insertFile(
            temporary.database,
            imageID: missingID,
            path: folderAURL.appending(path: "missing.png").path,
            folderID: folderAID,
            isMissing: true
        )

        let tagID = try await insertTag(temporary.database, name: "portrait")
        try await attachTag(temporary.database, imageID: favoriteID, tagID: tagID)

        let favorites = try await temporary.database.fetchItems(
            filter: .favorites,
            referenceDate: referenceDate
        )
        #expect(favorites.map(\.sha256) == ["favorite"])

        let rating = try await temporary.database.fetchItems(
            filter: .ratingAtLeast(4),
            referenceDate: referenceDate
        )
        #expect(rating.map(\.sha256) == ["favorite"])

        let missing = try await temporary.database.fetchItems(
            filter: .missing,
            referenceDate: referenceDate
        )
        #expect(missing.map(\.sha256) == ["missing"])

        let folderA = try await temporary.database.fetchItems(
            filter: .folder(folderAID),
            referenceDate: referenceDate
        )
        #expect(folderA.map(\.sha256) == ["favorite"])

        let tagged = try await temporary.database.fetchItems(
            filter: .tag(tagID),
            referenceDate: referenceDate
        )
        #expect(tagged.map(\.sha256) == ["favorite"])

        let recentlyViewed = try await temporary.database.fetchItems(
            filter: .recentlyViewed,
            referenceDate: referenceDate
        )
        #expect(recentlyViewed.map(\.sha256) == ["regular"])

        let recentlyAdded = try await temporary.database.fetchItems(
            filter: .recentlyAdded,
            referenceDate: referenceDate
        )
        #expect(recentlyAdded.map(\.sha256) == ["missing", "regular", "favorite"])

        let allCount = try await temporary.database.fetchCount(
            filter: .all,
            referenceDate: referenceDate
        )
        let favoriteCount = try await temporary.database.fetchCount(
            filter: .favorites,
            referenceDate: referenceDate
        )
        let ratingCount = try await temporary.database.fetchCount(
            filter: .ratingAtLeast(4),
            referenceDate: referenceDate
        )
        let missingCount = try await temporary.database.fetchCount(
            filter: .missing,
            referenceDate: referenceDate
        )
        let folderACount = try await temporary.database.fetchCount(
            filter: .folder(folderAID),
            referenceDate: referenceDate
        )
        let tagCount = try await temporary.database.fetchCount(
            filter: .tag(tagID),
            referenceDate: referenceDate
        )
        let recentlyViewedCount = try await temporary.database.fetchCount(
            filter: .recentlyViewed,
            referenceDate: referenceDate
        )
        let recentlyAddedCount = try await temporary.database.fetchCount(
            filter: .recentlyAdded,
            referenceDate: referenceDate
        )

        #expect(allCount == 3)
        #expect(favoriteCount == 1)
        #expect(ratingCount == 1)
        #expect(missingCount == 1)
        #expect(folderACount == 1)
        #expect(tagCount == 1)
        #expect(recentlyViewedCount == 1)
        #expect(recentlyAddedCount == 3)
    }

    @Test("folder filter prefers a file inside that folder")
    func folderFilterPrefersItsOwnFile() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderAURL = try makeFolder(temporary, name: "folder-a")
        let folderBURL = try makeFolder(temporary, name: "folder-b")
        let folderAID = try await insertFolder(temporary.database, path: folderAURL.path)
        let folderBID = try await insertFolder(temporary.database, path: folderBURL.path)

        let imageID = try await insertImage(temporary.database, sha256: "shared")
        let pathInA = folderAURL.appending(path: "a.png").path
        let pathInB = folderBURL.appending(path: "b.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: pathInA,
            folderID: folderAID
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: pathInB,
            folderID: folderBID
        )

        let inA = try await temporary.database.fetchItems(filter: .folder(folderAID))
        #expect(inA.count == 1)
        #expect(inA[0].sourcePath == pathInA)

        let inB = try await temporary.database.fetchItems(filter: .folder(folderBID))
        #expect(inB.count == 1)
        #expect(inB[0].sourcePath == pathInB)

        let all = try await temporary.database.fetchItems(filter: .all)
        #expect(all.count == 1)
    }

    @Test("duplicate content is one image with multiple files")
    func duplicateContentIsOneImage() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "folder-a")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "same-content")

        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: folderURL.appending(path: "copy-1.png").path,
            folderID: folderID
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: folderURL.appending(path: "copy-2.png").path,
            folderID: folderID
        )

        let items = try await temporary.database.fetchItems(filter: .all)
        let count = try await temporary.database.fetchCount(filter: .all)
        #expect(items.count == 1)
        #expect(items[0].imageID == imageID)
        #expect(items[0].liveFileCount == 2)
        #expect(count == 1)
    }

    @Test("a registered live file is preferred over an unregistered live file")
    func registeredFileIsPreferredOverUnregistered() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "folder-a")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "registered-preference")

        let unregisteredPath = temporary.directory
            .appending(path: "outside/unregistered.png").path
        let registeredPath = folderURL.appending(path: "registered.png").path
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: unregisteredPath,
            folderID: nil
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: registeredPath,
            folderID: folderID
        )

        let items = try await temporary.database.fetchItems(filter: .all)
        #expect(items.count == 1)
        #expect(items[0].sourcePath == registeredPath)
        #expect(items[0].sourceFolderID == folderID)
        #expect(items[0].liveFileCount == 2)
    }

    @Test("representative file follows folder registration order")
    func representativeFollowsRegistrationOrder() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderAURL = try makeFolder(temporary, name: "folder-a")
        let folderBURL = try makeFolder(temporary, name: "folder-b")
        let folderAID = try await insertFolder(temporary.database, path: folderAURL.path)
        let folderBID = try await insertFolder(temporary.database, path: folderBURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "registration-order")

        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: folderBURL.appending(path: "b.png").path,
            folderID: folderBID
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: folderAURL.appending(path: "a.png").path,
            folderID: folderAID
        )

        let items = try await temporary.database.fetchItems(filter: .all)
        #expect(items.count == 1)
        #expect(items[0].sourceFolderID == folderAID)
    }
}

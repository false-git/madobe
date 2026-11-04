import Foundation
import Testing
@testable import Madobe

@Suite("Library metadata and filters")
struct LibraryMetadataTests {
    @Test("ratings, favorites, tags, and counts persist")
    @MainActor
    func metadataAndCounts() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let fixture = try await makeFixture(
            temporary,
            images: [
                (sha: "a", rating: 5, favorite: false),
                (sha: "b", rating: 2, favorite: true),
                (sha: "c", rating: 0, favorite: false),
            ]
        )
        defer { try? fixture.store.database?.pool.close() }

        let a = fixture.imageIDs[0]
        let b = fixture.imageIDs[1]

        #expect(fixture.store.items.count == 3)
        #expect(fixture.store.count(for: .all) == 3)
        #expect(fixture.store.count(for: .favorites) == 1)
        #expect(fixture.store.count(for: .ratingAtLeast(4)) == 1)
        #expect(fixture.store.count(for: .recentlyViewed) == 0)
        #expect(fixture.store.count(for: .missing) == 0)

        await fixture.store.addTag(name: "portrait", to: a)
        let portraitID = try #require(
            fixture.store.tags.first(where: { $0.name == "portrait" })?.id
        )
        #expect(fixture.store.count(for: .tag(portraitID)) == 1)

        await fixture.store.setRating(4, for: b)
        let storedBRating = try await fetchRating(temporary.database, imageID: b)
        #expect(storedBRating == 4)
        #expect(fixture.store.items.first(where: { $0.id == b })?.rating == 4)
        #expect(fixture.store.count(for: .ratingAtLeast(4)) == 2)

        await fixture.store.toggleFavorite(for: a)
        let storedAFavorite = try await fetchFavorite(temporary.database, imageID: a)
        #expect(storedAFavorite == true)
        #expect(fixture.store.count(for: .favorites) == 2)

        await fixture.store.addTag(name: "landscape", to: a)
        let aTags = await fixture.store.tags(for: a)
        #expect(aTags.map(\.name).sorted() == ["landscape", "portrait"])

        let landscapeID = try #require(
            fixture.store.tags.first(where: { $0.name == "landscape" })?.id
        )
        #expect(fixture.store.count(for: .tag(landscapeID)) == 1)

        await fixture.store.addTag(name: "landscape", to: a)
        let aTagsAfterDuplicate = await fixture.store.tags(for: a)
        #expect(aTagsAfterDuplicate.count == 2)

        await fixture.store.removeTag(tagID: portraitID, from: a)
        let aTagsAfterRemoval = await fixture.store.tags(for: a)
        #expect(aTagsAfterRemoval.map(\.name) == ["landscape"])
        #expect(fixture.store.count(for: .tag(portraitID)) == 0)

        await fixture.store.setRating(9, for: a)
        let clampedHigh = try await fetchRating(temporary.database, imageID: a)
        #expect(clampedHigh == 5)

        await fixture.store.setRating(-3, for: a)
        let clampedLow = try await fetchRating(temporary.database, imageID: a)
        #expect(clampedLow == 0)
        #expect(fixture.store.count(for: .ratingAtLeast(4)) == 1)
    }

    @Test("membership-sensitive filters update after edits")
    @MainActor
    func filtersFollowEdits() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let fixture = try await makeFixture(
            temporary,
            images: [
                (sha: "a", rating: 5, favorite: true),
                (sha: "b", rating: 2, favorite: false),
            ]
        )
        defer { try? fixture.store.database?.pool.close() }

        let a = fixture.imageIDs[0]
        let b = fixture.imageIDs[1]

        fixture.store.filter = .favorites
        await fixture.store.reloadItems()
        #expect(fixture.store.items.map(\.id) == [a])

        await fixture.store.toggleFavorite(for: a)
        #expect(fixture.store.items.isEmpty)

        fixture.store.filter = .ratingAtLeast(4)
        await fixture.store.reloadItems()
        #expect(fixture.store.items.map(\.id) == [a])

        await fixture.store.setRating(3, for: a)
        #expect(fixture.store.items.isEmpty)

        fixture.store.filter = .all
        await fixture.store.reloadItems()

        await fixture.store.addTag(name: "landscape", to: a)
        let landscapeID = try #require(
            fixture.store.tags.first(where: { $0.name == "landscape" })?.id
        )

        fixture.store.filter = .tag(landscapeID)
        await fixture.store.reloadItems()
        #expect(fixture.store.items.map(\.id) == [a])

        await fixture.store.removeTag(tagID: landscapeID, from: a)
        #expect(fixture.store.items.isEmpty)

        fixture.store.filter = .all
        await fixture.store.reloadItems()
        #expect(fixture.store.items.map(\.id).sorted() == [a, b].sorted())
    }

    @Test("recently viewed waits for the dwell delay and records counts")
    @MainActor
    func recentlyViewed() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let fixture = try await makeFixture(
            temporary,
            images: [
                (sha: "a", rating: 0, favorite: false),
                (sha: "b", rating: 0, favorite: false),
            ]
        )
        defer { try? fixture.store.database?.pool.close() }

        let a = fixture.imageIDs[0]
        let b = fixture.imageIDs[1]

        let recorded = fixture.store.scheduleViewRecording(
            imageID: a,
            after: .milliseconds(50)
        )
        await recorded.value

        #expect(fixture.store.count(for: .recentlyViewed) == 1)
        var aItem = fixture.store.items.first(where: { $0.id == a })
        #expect(aItem?.viewCount == 1)
        #expect(aItem?.lastViewedAt != nil)

        let countBeforeCancellation = aItem?.viewCount ?? 0
        let cancelled = fixture.store.scheduleViewRecording(
            imageID: a,
            after: .milliseconds(200)
        )
        cancelled.cancel()
        try await Task.sleep(for: .milliseconds(300))

        aItem = fixture.store.items.first(where: { $0.id == a })
        #expect(aItem?.viewCount == countBeforeCancellation)

        await fixture.store.recordView(imageID: a)
        aItem = fixture.store.items.first(where: { $0.id == a })
        #expect(aItem?.viewCount == countBeforeCancellation + 1)
        #expect(fixture.store.count(for: .recentlyViewed) == 1)

        try await Task.sleep(for: .milliseconds(10))
        await fixture.store.recordView(imageID: b)
        #expect(fixture.store.count(for: .recentlyViewed) == 2)

        fixture.store.filter = .recentlyViewed
        await fixture.store.reloadItems()
        #expect(fixture.store.items.map(\.id) == [b, a])
    }

    @Test("tag names are NFC-normalized and deduplicated")
    @MainActor
    func tagNormalization() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let fixture = try await makeFixture(
            temporary,
            images: [(sha: "a", rating: 0, favorite: false)]
        )
        defer { try? fixture.store.database?.pool.close() }

        let imageID = fixture.imageIDs[0]
        let nfc = "が"
        let nfd = nfc.decomposedStringWithCanonicalMapping

        await fixture.store.addTag(name: "  \(nfd)  ", to: imageID)
        let first = await fixture.store.tags(for: imageID)
        #expect(first.map(\.name) == [nfc])

        await fixture.store.addTag(name: nfc, to: imageID)
        let second = await fixture.store.tags(for: imageID)
        #expect(second.count == 1)
    }

    private struct Fixture {
        let store: LibraryStore
        let imageIDs: [Int64]
        let folderID: Int64
    }

    @MainActor
    private func makeFixture(
        _ temporary: TemporaryLibrary,
        images: [(sha: String, rating: Int, favorite: Bool)]
    ) async throws -> Fixture {
        let folderURL = try makeFolder(temporary, name: "library")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)

        var imageIDs: [Int64] = []
        for (index, spec) in images.enumerated() {
            let imageID = try await insertImage(
                temporary.database,
                sha256: spec.sha,
                rating: spec.rating,
                isFavorite: spec.favorite
            )
            _ = try await insertFile(
                temporary.database,
                imageID: imageID,
                path: folderURL.appending(path: "img\(index).png").path,
                folderID: folderID
            )
            imageIDs.append(imageID)
        }

        let store = LibraryStore(databaseURL: temporary.databaseURL)
        await store.start()
        return Fixture(store: store, imageIDs: imageIDs, folderID: folderID)
    }
}

import Foundation
import Testing
@testable import Madobe

@Suite("Search query builder")
struct FTSQueryBuilderTests {
    @Test("words become ANDed prefix tokens")
    func words() {
        #expect(FTSQueryBuilder.make("red dress") == #""red"* AND "dress"*"#)
    }

    @Test("quoted phrase stays a phrase")
    func phrase() {
        #expect(FTSQueryBuilder.make(#""red dress" hat"#) == #""red dress" AND "hat"*"#)
    }

    @Test("empty and punctuation-only input is ignored")
    func emptyInput() {
        #expect(FTSQueryBuilder.make("   ") == nil)
        #expect(FTSQueryBuilder.make("***") == nil)
        #expect(FTSQueryBuilder.make("\"\"") == nil)
    }

    @Test("at most eight tokens are used")
    func tokenLimit() {
        let query = FTSQueryBuilder.make("a b c d e f g h i j")
        #expect(query?.components(separatedBy: " AND ").count == 8)
    }

    @Test("reserved words and wildcards are quoted")
    func reservedWords() {
        #expect(FTSQueryBuilder.make("OR") == #""OR"*"#)
        #expect(FTSQueryBuilder.make("*") == nil)
    }
}

@Suite("Search and filters")
struct SearchTests {
    private struct Fixture {
        let temporary: TemporaryLibrary
        let imageIDs: [Int64]
    }

    private func makeFixture() async throws -> Fixture {
        let temporary = try TemporaryLibrary()
        let a = try await insertImage(
            temporary.database,
            sha256: "search-a",
            rating: 5,
            isFavorite: true
        )
        let b = try await insertImage(
            temporary.database,
            sha256: "search-b",
            rating: 2,
            isFavorite: true
        )
        let c = try await insertImage(
            temporary.database,
            sha256: "search-c",
            rating: 4
        )

        _ = try await temporary.database.updateMetadata([
            MetadataUpdate(
                imageID: a,
                metadata: ParsedMetadata(
                    prompt: "masterpiece, red dress, 1girl",
                    negativePrompt: "lowres",
                    seed: 100,
                    model: "model-a",
                    sampler: "Euler a",
                    steps: 20,
                    cfgScale: 7,
                    loras: [LoraEntry(name: "lora-x", weight: 0.8)],
                    rawParameters: "a"
                ),
                state: .parsed
            ),
            MetadataUpdate(
                imageID: b,
                metadata: ParsedMetadata(
                    prompt: "blue sky, landscape",
                    negativePrompt: "blurry",
                    seed: 200,
                    model: "model-b",
                    loras: [LoraEntry(name: "lora-y", weight: 0.5)],
                    rawParameters: "b"
                ),
                state: .parsed
            ),
            MetadataUpdate(
                imageID: c,
                metadata: ParsedMetadata(
                    prompt: "red hat, portrait",
                    seed: 300,
                    model: "model-a",
                    loras: [LoraEntry(name: "lora-x", weight: 0.6)],
                    rawParameters: "c"
                ),
                state: .parsed
            ),
        ])

        return Fixture(temporary: temporary, imageIDs: [a, b, c])
    }

    @Test("searches prompt and negative prompt")
    func searchesPromptAndNegative() async throws {
        let fixture = try await makeFixture()
        defer { fixture.temporary.cleanup() }

        let red = try await fixture.temporary.database.fetchItems(
            query: LibraryQuery(searchText: "red")
        )
        #expect(red.map(\.imageID) == [fixture.imageIDs[0], fixture.imageIDs[2]])
        #expect(
            try await fixture.temporary.database.fetchCount(
                query: LibraryQuery(searchText: "red")
            ) == 2
        )

        let negative = try await fixture.temporary.database.fetchItems(
            query: LibraryQuery(searchText: "lowres")
        )
        #expect(negative.map(\.imageID) == [fixture.imageIDs[0]])

        let none = try await fixture.temporary.database.fetchItems(
            query: LibraryQuery(searchText: "zzzz")
        )
        #expect(none.isEmpty)
    }

    @Test("filters by model, seed, LoRA, and rating")
    func structuredFilters() async throws {
        let fixture = try await makeFixture()
        defer { fixture.temporary.cleanup() }
        let database = fixture.temporary.database

        let model = try await database.fetchItems(
            query: LibraryQuery(model: "model-a")
        )
        #expect(model.map(\.imageID) == [fixture.imageIDs[0], fixture.imageIDs[2]])

        let seed = try await database.fetchItems(
            query: LibraryQuery(seed: 200)
        )
        #expect(seed.map(\.imageID) == [fixture.imageIDs[1]])

        let lora = try await database.fetchItems(
            query: LibraryQuery(loraName: "lora-x")
        )
        #expect(lora.map(\.imageID) == [fixture.imageIDs[0], fixture.imageIDs[2]])

        let rating = try await database.fetchItems(
            query: LibraryQuery(minimumRating: 4)
        )
        #expect(rating.map(\.imageID) == [fixture.imageIDs[0], fixture.imageIDs[2]])

        let models = try await database.fetchModels()
        #expect(models == ["model-a", "model-b"])
    }

    @Test("combines search with filters and counts consistently")
    func combinedFilters() async throws {
        let fixture = try await makeFixture()
        defer { fixture.temporary.cleanup() }
        let database = fixture.temporary.database

        let query = LibraryQuery(
            filter: .favorites,
            searchText: "red",
            model: "model-a",
            minimumRating: 4
        )
        let items = try await database.fetchItems(query: query)
        #expect(items.map(\.imageID) == [fixture.imageIDs[0]])
        #expect(try await database.fetchCount(query: query) == items.count)
    }

    @Test("collection search keeps manual order")
    func collectionSearchPreservesManualOrder() async throws {
        let fixture = try await makeFixture()
        defer { fixture.temporary.cleanup() }
        let database = fixture.temporary.database

        let collection = try await database.createCollection(name: "search-order")
        let collectionID = try #require(collection.id)
        _ = try await database.addImages(
            [fixture.imageIDs[2], fixture.imageIDs[1], fixture.imageIDs[0]],
            toCollection: collectionID
        )

        let items = try await database.fetchItems(
            query: LibraryQuery(
                filter: .collection(collectionID),
                searchText: "red"
            ),
            sort: .manual
        )
        #expect(items.map(\.imageID) == [fixture.imageIDs[2], fixture.imageIDs[0]])
        #expect(
            try await database.fetchCount(
                query: LibraryQuery(
                    filter: .collection(collectionID),
                    searchText: "red"
                )
            ) == 2
        )
    }

    @Test("invalid FTS operators do not make the query throw")
    func invalidOperatorsAreSafe() async throws {
        let fixture = try await makeFixture()
        defer { fixture.temporary.cleanup() }

        let items = try await fixture.temporary.database.fetchItems(
            query: LibraryQuery(searchText: "*** ( )")
        )
        #expect(items.count == 3)
    }

    @Test("rating floor combines sidebar and search filters")
    func ratingFloorCombines() {
        let query = LibraryQuery(
            filter: .ratingAtLeast(4),
            minimumRating: 3
        )
        #expect(query.effectiveMinimumRating == 4)
    }
}

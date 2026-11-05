import Foundation
import Testing
@testable import Madobe

@Suite("Recent filters")
struct RecentFilterTests {
    @Test("recently added includes the exact 7-day boundary and excludes older images")
    func recentlyAddedBoundary() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let exact = try await insertImage(
            temporary.database,
            sha256: "recent-boundary-exact",
            addedAt: ISO8601Timestamp.string(
                from: referenceDate.addingTimeInterval(-RecentFilterLimits.window)
            )
        )
        let older = try await insertImage(
            temporary.database,
            sha256: "recent-boundary-older",
            addedAt: ISO8601Timestamp.string(
                from: referenceDate.addingTimeInterval(-RecentFilterLimits.window - 1)
            )
        )

        let items = try await temporary.database.fetchItems(
            filter: .recentlyAdded,
            referenceDate: referenceDate
        )
        #expect(items.map(\.imageID) == [exact])
        #expect(try await temporary.database.fetchCount(
            filter: .recentlyAdded,
            referenceDate: referenceDate
        ) == 1)
        #expect(!items.map(\.imageID).contains(older))
    }

    @Test("recently added is limited to the newest 200 and the count matches")
    func recentlyAddedLimit() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        var imageIDs: [Int64] = []
        for index in 0...200 {
            let imageID = try await insertImage(
                temporary.database,
                sha256: String(format: "recent-added-%03d", index),
                addedAt: ISO8601Timestamp.string(
                    from: referenceDate.addingTimeInterval(-Double(index))
                )
            )
            imageIDs.append(imageID)
        }

        let items = try await temporary.database.fetchItems(
            filter: .recentlyAdded,
            referenceDate: referenceDate
        )
        let count = try await temporary.database.fetchCount(
            filter: .recentlyAdded,
            referenceDate: referenceDate
        )

        #expect(items.count == RecentFilterLimits.limit)
        #expect(count == items.count)
        #expect(items.map(\.imageID) == Array(imageIDs.prefix(200)))
        #expect(!items.map(\.imageID).contains(imageIDs[200]))
    }

    @Test("recently viewed excludes NULL and older than 7 days")
    func recentlyViewedBoundary() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let exact = try await insertImage(
            temporary.database,
            sha256: "recent-viewed-exact",
            addedAt: ISO8601Timestamp.string(from: referenceDate),
            lastViewedAt: ISO8601Timestamp.string(
                from: referenceDate.addingTimeInterval(-RecentFilterLimits.window)
            )
        )
        let older = try await insertImage(
            temporary.database,
            sha256: "recent-viewed-older",
            addedAt: ISO8601Timestamp.string(from: referenceDate),
            lastViewedAt: ISO8601Timestamp.string(
                from: referenceDate.addingTimeInterval(-RecentFilterLimits.window - 1)
            )
        )
        let neverViewed = try await insertImage(
            temporary.database,
            sha256: "recent-viewed-null",
            addedAt: ISO8601Timestamp.string(from: referenceDate)
        )

        let items = try await temporary.database.fetchItems(
            filter: .recentlyViewed,
            referenceDate: referenceDate
        )
        #expect(items.map(\.imageID) == [exact])
        #expect(try await temporary.database.fetchCount(
            filter: .recentlyViewed,
            referenceDate: referenceDate
        ) == 1)
        #expect(!items.map(\.imageID).contains(older))
        #expect(!items.map(\.imageID).contains(neverViewed))
    }

    @Test("recently viewed is limited to the newest 200 and the count matches")
    func recentlyViewedLimit() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        var imageIDs: [Int64] = []
        for index in 0...200 {
            let imageID = try await insertImage(
                temporary.database,
                sha256: String(format: "recent-viewed-%03d", index),
                addedAt: ISO8601Timestamp.string(from: referenceDate),
                lastViewedAt: ISO8601Timestamp.string(
                    from: referenceDate.addingTimeInterval(-Double(index))
                )
            )
            imageIDs.append(imageID)
        }

        let items = try await temporary.database.fetchItems(
            filter: .recentlyViewed,
            referenceDate: referenceDate
        )
        let count = try await temporary.database.fetchCount(
            filter: .recentlyViewed,
            referenceDate: referenceDate
        )

        #expect(items.count == RecentFilterLimits.limit)
        #expect(count == items.count)
        #expect(items.map(\.imageID) == Array(imageIDs.prefix(200)))
        #expect(!items.map(\.imageID).contains(imageIDs[200]))
    }
}

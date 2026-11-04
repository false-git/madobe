import Foundation
import Testing
@testable import Madobe

@Suite("Target collection")
struct TargetCollectionTests {
    @Test("persists the target and validates missing collections")
    @MainActor
    func persistsAndValidatesTarget() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }
        let suiteName = "madobe-target-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(
            databaseURL: temporary.databaseURL,
            defaults: defaults
        )
        await store.start()
        let collection = try #require(await store.createCollection(name: "target"))
        let collectionID = try #require(collection.id)

        store.setTargetCollection(collection)
        #expect(store.targetCollectionID == collectionID)
        #expect(store.targetCollection?.name == "target")
        #expect(store.feedback?.style == .info)

        try? store.database?.pool.close()

        let reopened = LibraryStore(
            databaseURL: temporary.databaseURL,
            defaults: defaults
        )
        await reopened.start()
        #expect(reopened.targetCollectionID == collectionID)
        #expect(reopened.targetCollection?.name == "target")
        try? reopened.database?.pool.close()
    }

    @Test("invalid persisted target is cleared")
    @MainActor
    func clearsInvalidTarget() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }
        let suiteName = "madobe-target-invalid-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("999", forKey: AppSettings.targetCollectionIDKey)

        let store = LibraryStore(
            databaseURL: temporary.databaseURL,
            defaults: defaults
        )
        await store.start()

        #expect(store.targetCollectionID == nil)
        #expect(defaults.string(forKey: AppSettings.targetCollectionIDKey) == nil)
        try? store.database?.pool.close()
    }

    @Test("adds selected images and reports duplicates")
    @MainActor
    func addsAndReportsDuplicates() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }
        let suiteName = "madobe-target-add-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(
            databaseURL: temporary.databaseURL,
            defaults: defaults
        )
        await store.start()
        let database = try #require(store.database)
        let first = try await insertImage(database, sha256: "target-a")
        let second = try await insertImage(database, sha256: "target-b")

        let collection = try #require(await store.createCollection(name: "add"))
        let collectionID = try #require(collection.id)
        store.setTargetCollection(collection)

        let added = await store.addToTargetCollection([first])
        #expect(added == .added(collectionName: "add", added: 1, skipped: 0))
        #expect(store.feedback?.message.contains("1枚追加") == true)

        let duplicate = await store.addToTargetCollection([first, second])
        #expect(duplicate == .added(collectionName: "add", added: 1, skipped: 1))
        #expect(store.feedback?.message.contains("1枚追加、1枚は追加済み") == true)

        let allDuplicate = await store.addToTargetCollection([first, second])
        #expect(allDuplicate == .added(collectionName: "add", added: 0, skipped: 2))
        #expect(store.feedback?.message.contains("追加済み") == true)

        let items = try await database.fetchItems(
            filter: .collection(collectionID),
            sort: .manual
        )
        #expect(Set(items.map(\.imageID)) == [first, second])
        try? store.database?.pool.close()
    }

    @Test("no target asks the caller for the picker")
    @MainActor
    func noTarget() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }
        let suiteName = "madobe-target-none-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(
            databaseURL: temporary.databaseURL,
            defaults: defaults
        )
        await store.start()
        let database = try #require(store.database)
        let imageID = try await insertImage(database, sha256: "target-none")

        let outcome = await store.addToTargetCollection([imageID])
        #expect(outcome == .noTarget)
        #expect(store.feedback == nil)
        try? store.database?.pool.close()
    }

    @Test("deleting the target clears the setting")
    @MainActor
    func deletingTargetClearsSetting() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }
        let suiteName = "madobe-target-delete-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(
            databaseURL: temporary.databaseURL,
            defaults: defaults
        )
        await store.start()
        let collection = try #require(await store.createCollection(name: "delete-me"))
        store.setTargetCollection(collection)

        await store.deleteCollection(collection)

        #expect(store.targetCollectionID == nil)
        #expect(defaults.string(forKey: AppSettings.targetCollectionIDKey) == nil)
        #expect(store.feedback?.message == "追加先を解除しました。")
        try? store.database?.pool.close()
    }

    @Test("feedback clears after its duration")
    @MainActor
    func feedbackClears() async throws {
        let suiteName = "madobe-feedback-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LibraryStore(databaseURL: nil, defaults: defaults)

        store.showFeedback("short", duration: .milliseconds(20))
        #expect(store.feedback?.message == "short")
        try await Task.sleep(for: .milliseconds(80))
        #expect(store.feedback == nil)
    }
}

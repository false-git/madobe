import Foundation
import Testing
@testable import Madobe

@Suite("Library runtime")
struct LibraryRuntimeTests {
    @Test("opens a database at the requested URL")
    @MainActor
    func opensDatabaseAtRequestedURL() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "madobe-runtime-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let databaseURL = directory
            .appending(path: "nested", directoryHint: .isDirectory)
            .appending(path: "library.sqlite")

        let runtime = LibraryRuntime(databaseURL: databaseURL)
        #expect(runtime.openError == nil)
        #expect(runtime.database != nil)
        #expect(runtime.service != nil)
        #expect(FileManager.default.fileExists(atPath: databaseURL.path))

        try? runtime.database?.pool.close()
    }
}

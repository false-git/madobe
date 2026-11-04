import Foundation
import Observation

/// アプリ起動時のDBオープン状態。M1のUIは変えず、失敗時だけバナーを出す。
@MainActor
@Observable
final class LibraryRuntime {
    private(set) var database: LibraryDatabase?
    private(set) var service: LibraryService?
    private(set) var openError: String?

    init(databaseURL: URL? = DatabaseLocation.databaseURL) {
        guard let databaseURL else { return }

        do {
            let database = try LibraryDatabase(url: databaseURL)
            self.database = database
            self.service = LibraryService(database: database)
        } catch {
            self.openError = String(describing: error)
        }
    }

    /// プレビュー用。実DBを開かない。
    static var preview: LibraryRuntime {
        LibraryRuntime(databaseURL: nil)
    }
}

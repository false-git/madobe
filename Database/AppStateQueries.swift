import Foundation
import GRDB

extension LibraryDatabase {
    /// 一度だけ実行する内部処理の完了記録を読む。
    func fetchAppStateValue(forKey key: String) async throws -> String? {
        try await pool.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value FROM app_state WHERE key = ?",
                arguments: [key]
            )
        }
    }

    /// 一度だけ実行する内部処理の完了記録を書く。同じキーは上書きする。
    func setAppStateValue(_ value: String, forKey key: String) async throws {
        try await pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO app_state (key, value)
                    VALUES (?, ?)
                    ON CONFLICT(key) DO UPDATE SET value = excluded.value
                    """,
                arguments: [key, value]
            )
        }
    }

    func removeAppStateValue(forKey key: String) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "DELETE FROM app_state WHERE key = ?",
                arguments: [key]
            )
        }
    }
}

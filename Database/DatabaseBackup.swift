import Foundation
import GRDB

enum DatabaseBackupError: Error, LocalizedError, Sendable {
    case failed(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .failed(let path, let reason):
            return "ライブラリDBのバックアップを作成できませんでした: \(path)\n\(reason)"
        }
    }
}

/// マイグレーション前のDBバックアップ。`VACUUM INTO` で整合性のある複製を作る。
enum DatabaseBackup {
    static let directoryName = "Backups"
    static let retentionCount = 3

    /// 既存DBに未適用のマイグレーションがあるときだけバックアップする。
    /// 新規DBや全版適用済みのDBでは何もしない。
    @discardableResult
    static func createIfNeeded(
        pool: DatabasePool,
        migrator: DatabaseMigrator,
        databaseURL: URL,
        backupDirectory: URL
    ) throws -> URL? {
        let applied = try pool.read { db in
            try migrator.appliedIdentifiers(db)
        }
        guard !applied.isEmpty else { return nil }
        guard !Set(migrator.migrations).isSubset(of: applied) else { return nil }
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }

        do {
            try FileManager.default.createDirectory(
                at: backupDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            throw DatabaseBackupError.failed(
                path: backupDirectory.path,
                reason: error.localizedDescription
            )
        }

        var destination = backupDirectory.appending(
            path: fileName(),
            directoryHint: .notDirectory
        )
        var suffix = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = backupDirectory.appending(
                path: fileName(suffix: suffix),
                directoryHint: .notDirectory
            )
            suffix += 1
        }

        do {
            try pool.vacuum(into: destination.path)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw DatabaseBackupError.failed(
                path: destination.path,
                reason: error.localizedDescription
            )
        }

        prune(in: backupDirectory)
        return destination
    }

    private static func fileName(date: Date = Date(), suffix: Int? = nil) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let base = "library-\(formatter.string(from: date))"
        if let suffix {
            return "\(base)-\(suffix).sqlite"
        }
        return "\(base).sqlite"
    }

    private static func prune(in directory: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }

        let backups = contents
            .filter {
                $0.lastPathComponent.hasPrefix("library-")
                    && $0.pathExtension == "sqlite"
            }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        for url in backups.dropFirst(retentionCount) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

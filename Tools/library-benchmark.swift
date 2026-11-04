import Foundation
import GRDB

// M2のスキャン性能確認用CLI。アプリ本体と同じ Database / Scanner 実装を使う。
//
// 使い方:
//   MADOBE_DATA_ROOT=/tmp/madobe-bench-db \
//     .build/MadobeBench [--walker bulk|enumerator|auto] [--concurrency N] \
//       [--force-missing] /path/to/folder-a [/path/to/folder-b ...]
//
// 同じデータルートで再実行すると差分スキャンになる。

@main
struct LibraryBenchmark {
    private struct Options {
        var folders: [String] = []
        var walker: WalkStrategy = ScanSettings.walkerStrategy
        var concurrency: Int?
        var allowsMassMissing = false
        var benchmarkFilters = false
        var enumerateOnly = false
        var collectionCount = 0
        var collectionSize = 0
        var seedImageCount = 0
        var createV1Schema = false
        var migrateOnly = false
    }

    static func main() async {
        let options: Options
        do {
            options = try parseArguments()
        } catch {
            print("error: \(error.localizedDescription)")
            printUsage()
            exit(1)
        }

        if options.enumerateOnly {
            do {
                for path in options.folders {
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    print("folder: \(url.path)")
                    var files = 0
                    var errors = 0
                    var summary: FolderWalkSummary?
                    let start = ContinuousClock.now

                    for try await event in FolderWalker(strategy: options.walker).walk(folder: url) {
                        switch event {
                        case .file:
                            files += 1
                            if files % 2_000 == 0 {
                                print("  ... \(files) files")
                            }
                        case .completed(let completed):
                            summary = completed
                            errors = completed.errorCount
                        }
                    }

                    let elapsed = milliseconds(start.duration(to: .now))
                    print("enumerate: files=\(files) errors=\(errors) completed=\(summary?.completed ?? false) duration=\(String(format: "%.1f", elapsed))ms")
                }
            } catch {
                print("error: \(error)")
                exit(1)
            }
            return
        }

        guard let dataRoot = ProcessInfo.processInfo.environment["MADOBE_DATA_ROOT"],
              !dataRoot.isEmpty else {
            print("error: MADOBE_DATA_ROOT is required")
            exit(1)
        }

        if options.createV1Schema {
            do {
                try createV1Database(seedImageCount: options.seedImageCount)
            } catch {
                print("error: \(error)")
                exit(1)
            }
            return
        }

        do {
            let openStart = ContinuousClock.now
            let database = try LibraryDatabase(url: DatabaseLocation.databaseURL)
            let openDuration = openStart.duration(to: .now)
            print(String(
                format: "db open: %.1fms (includes backup and migration)",
                milliseconds(openDuration)
            ))

            if options.migrateOnly {
                try database.pool.close()
                return
            }

            var knownFolders = try await database.fetchFolders()
            var allNewFileIDs: [Int64] = []

            for path in options.folders {
                let normalized = PathNormalizer.folderPath(URL(fileURLWithPath: path, isDirectory: true))
                let folder: FolderRecord

                if let existing = knownFolders.first(where: { $0.path == normalized }) {
                    folder = existing
                } else {
                    folder = try await database.addFolder(path: path)
                    knownFolders.append(folder)
                }

                print("folder: \(folder.path)")
                let coordinator = ScanCoordinator(
                    database: database,
                    walker: FolderWalker(strategy: options.walker),
                    concurrency: options.concurrency,
                    allowsMassMissing: options.allowsMassMissing
                )

                var summary: ScanSummary?
                var lastReported = 0

                for try await event in coordinator.scan(folder: folder) {
                    switch event {
                    case .progress(let progress):
                        if progress.filesSeen - lastReported >= 500 {
                            lastReported = progress.filesSeen
                            print("  ... seen=\(progress.filesSeen) hashed=\(progress.filesHashed) images=+\(progress.insertedImages) files=+\(progress.insertedFiles)")
                        }

                    case .completed(let completed):
                        summary = completed
                    }
                }

                guard let summary else {
                    print("scan did not complete")
                    exit(1)
                }

                allNewFileIDs.append(contentsOf: summary.newFileIDs)
                printSummary(summary)
            }

            if !allNewFileIDs.isEmpty {
                let moved = try await database.coalesceMoves(newFileIDs: allNewFileIDs)
                if moved > 0 {
                    print("cross-folder moves: \(moved)")
                }
            }

            if options.seedImageCount > 0 {
                let seeded = try await seedImages(database, count: options.seedImageCount)
                print("seeded images: \(seeded)")
            }

            if options.benchmarkFilters {
                try await runFilterBenchmark(database)
            }

            if options.collectionCount > 0 {
                try await runCollectionBenchmark(
                    database,
                    collectionCount: options.collectionCount,
                    collectionSize: options.collectionSize
                )
            }

            try database.pool.close()
        } catch {
            print("error: \(error)")
            exit(1)
        }
    }

    private static func printSummary(_ summary: ScanSummary) {
        print("scan: files=\(summary.filesSeen) hashed=\(summary.filesHashed) unchanged=\(summary.unchangedFiles) updated=\(summary.updatedFiles) relinked=\(summary.relinkedFiles) images=+\(summary.insertedImages) files=+\(summary.insertedFiles) duplicates=\(summary.duplicateContents) missing=\(summary.missingFiles) moved=\(summary.movedFiles) errors=\(summary.errorCount) cancelled=\(summary.cancelled)")
        print(String(
            format: "  enumerate=%.1fms hashWork=%.1fms write=%.1fms total=%.1fms",
            milliseconds(summary.enumerateDuration),
            milliseconds(summary.hashWorkDuration),
            milliseconds(summary.writeDuration),
            milliseconds(summary.totalDuration)
        ))
        print("  missingSkipped safety=\(summary.missingSkippedForSafety) incomplete=\(summary.missingSkippedForIncompleteScan)")
    }

    private static func parseArguments() throws -> Options {
        var options = Options()
        var index = 1

        while index < CommandLine.arguments.count {
            let argument = CommandLine.arguments[index]

            switch argument {
            case "--walker":
                index += 1
                guard index < CommandLine.arguments.count else {
                    throw BenchmarkError.missingValue("--walker")
                }
                switch CommandLine.arguments[index].lowercased() {
                case "bulk": options.walker = .bulk
                case "enumerator": options.walker = .enumerator
                case "auto": options.walker = .automatic
                default: throw BenchmarkError.invalidValue("--walker", CommandLine.arguments[index])
                }

            case "--concurrency":
                index += 1
                guard index < CommandLine.arguments.count,
                      let value = Int(CommandLine.arguments[index]),
                      value > 0 else {
                    throw BenchmarkError.missingValue("--concurrency")
                }
                options.concurrency = value

            case "--force-missing":
                options.allowsMassMissing = true

            case "--filters":
                options.benchmarkFilters = true

            case "--enumerate-only":
                options.enumerateOnly = true

            case "--collections":
                index += 1
                guard index < CommandLine.arguments.count,
                      let value = Int(CommandLine.arguments[index]),
                      value > 0 else {
                    throw BenchmarkError.missingValue("--collections")
                }
                options.collectionCount = value

            case "--collection-size":
                index += 1
                guard index < CommandLine.arguments.count,
                      let value = Int(CommandLine.arguments[index]),
                      value > 0 else {
                    throw BenchmarkError.missingValue("--collection-size")
                }
                options.collectionSize = value

            case "--seed-images":
                index += 1
                guard index < CommandLine.arguments.count,
                      let value = Int(CommandLine.arguments[index]),
                      value >= 0 else {
                    throw BenchmarkError.missingValue("--seed-images")
                }
                options.seedImageCount = value

            case "--create-v1":
                options.createV1Schema = true

            case "--migrate-only":
                options.migrateOnly = true

            case "--help", "-h":
                printUsage()
                exit(0)

            default:
                options.folders.append(argument)
            }

            index += 1
        }

        guard !options.folders.isEmpty || options.createV1Schema || options.migrateOnly else {
            throw BenchmarkError.noFolders
        }
        return options
    }

    private static func printUsage() {
        print("usage: MadobeBench [--walker bulk|enumerator|auto] [--concurrency N] [--force-missing] [--filters] [--enumerate-only] [--collections N] [--collection-size M] [--seed-images N] [--create-v1] [--migrate-only] <folder> [folder ...]")
        print("env: MADOBE_DATA_ROOT=/path/to/db-root")
    }

    private static func runFilterBenchmark(_ database: LibraryDatabase) async throws {
        let folders = try await database.fetchFolders()
        let tags = try await database.fetchTags()

        var filters: [(name: String, filter: LibraryFilter)] = [
            ("all", .all),
            ("favorites", .favorites),
            ("rating4", .ratingAtLeast(4)),
            ("recentlyAdded", .recentlyAdded),
            ("recentlyViewed", .recentlyViewed),
            ("missing", .missing),
        ]
        if let id = folders.first?.id {
            filters.append(("folder", .folder(id)))
        }
        if let id = tags.first?.id {
            filters.append(("tag", .tag(id)))
        }

        for entry in filters {
            let start = ContinuousClock.now
            let items = try await database.fetchItems(filter: entry.filter)
            let elapsed = milliseconds(start.duration(to: .now))
            let count = try await database.fetchCount(filter: entry.filter)
            print("filter \(entry.name): items=\(items.count) count=\(count) query=\(String(format: "%.1f", elapsed))ms")
        }
    }

    /// M3の移行計測用に、v1スキーマのDBと合成画像行を作る。
    private static func createV1Database(seedImageCount: Int) throws {
        let databaseURL = DatabaseLocation.databaseURL
        let dataRoot = DatabaseLocation.dataRootURL
        try FileManager.default.createDirectory(
            at: dataRoot,
            withIntermediateDirectories: true
        )

        for suffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: databaseURL.path + suffix)
            try? FileManager.default.removeItem(at: url)
        }
        let backupDirectory = dataRoot.appending(
            path: DatabaseBackup.directoryName,
            directoryHint: .isDirectory
        )
        try? FileManager.default.removeItem(at: backupDirectory)

        let queue = try DatabaseQueue(path: databaseURL.path)
        try Migrations.v1OnlyMigrator.migrate(queue)

        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO folders (path, added_at) VALUES (?, ?)",
                arguments: ["/tmp/madobe-bench-v1", ISO8601Timestamp.now()]
            )
            let folderID = db.lastInsertedRowID

            let imageStatement = try db.makeStatement(sql: """
                INSERT INTO images
                  (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                VALUES (?, 10, 10, 'png', 0, 0, ?, 0)
                """)
            let fileStatement = try db.makeStatement(sql: """
                INSERT INTO image_files
                  (image_id, path, folder_id, file_name, size, mtime, is_missing, sort_key)
                VALUES (?, ?, ?, ?, 100, ?, 0, ?)
                """)
            let addedAt = ISO8601Timestamp.now()

            for index in 0..<seedImageCount {
                try imageStatement.execute(
                    arguments: ["bench-v1-\(index)", addedAt]
                )
                let imageID = db.lastInsertedRowID
                let fileName = String(format: "img%05d.png", index)
                let path = "/tmp/madobe-bench-v1/\(fileName)"
                try fileStatement.execute(arguments: [
                    imageID, path, folderID, fileName,
                    Double(index), SortKey.make(from: path),
                ])
            }
        }
        try queue.close()

        print("created v1 database: images=\(seedImageCount) path=\(databaseURL.path)")
    }

    /// コレクション計測用に、ファイル実体を持たない画像行をDBへ直接入れる。
    /// 走査性能ではなく、クエリと並べ替えの性能を測るためのもの。
    private static func seedImages(
        _ database: LibraryDatabase,
        count: Int
    ) async throws -> Int {
        try await database.pool.write { db in
            let statement = try db.makeStatement(sql: """
                INSERT OR IGNORE INTO images
                  (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                VALUES (?, 10, 10, 'png', 0, 0, ?, 0)
                """)
            let addedAt = ISO8601Timestamp.now()
            var inserted = 0
            for index in 0..<count {
                try statement.execute(arguments: ["bench-seed-\(index)", addedAt])
                inserted += db.changesCount
            }
            return inserted
        }
    }

    private static func runCollectionBenchmark(
        _ database: LibraryDatabase,
        collectionCount: Int,
        collectionSize: Int
    ) async throws {
        let needed = collectionCount * collectionSize
        let imageIDs = try await database.pool.read { db in
            try Int64.fetchAll(
                db,
                sql: "SELECT id FROM images ORDER BY id ASC LIMIT ?",
                arguments: [needed]
            )
        }

        guard !imageIDs.isEmpty else {
            print("collections: no images")
            return
        }

        print("collections: requested=\(needed) available=\(imageIDs.count)")

        for collectionIndex in 0..<collectionCount {
            let start = collectionIndex * collectionSize
            guard start < imageIDs.count else { break }
            let end = min(start + collectionSize, imageIDs.count)
            let slice = Array(imageIDs[start..<end])

            let collection = try await database.createCollection(
                name: String(format: "bench-%03d", collectionIndex)
            )
            guard let collectionID = collection.id else { continue }

            let addStart = ContinuousClock.now
            let added = try await database.addImages(slice, toCollection: collectionID)
            let addDuration = addStart.duration(to: .now)

            let queryStart = ContinuousClock.now
            let items = try await database.fetchItems(
                filter: .collection(collectionID),
                sort: .manual
            )
            let queryDuration = queryStart.duration(to: .now)
            let count = try await database.fetchCount(filter: .collection(collectionID))

            let moveStart = ContinuousClock.now
            let moved = try await database.moveImages(
                inCollection: collectionID,
                moving: [slice[slice.count - 1]],
                toIndex: 0
            )
            let moveDuration = moveStart.duration(to: .now)

            let removeStart = ContinuousClock.now
            let removed = try await database.removeImages(
                [moved.first ?? slice[0]],
                fromCollection: collectionID
            )
            let removeDuration = removeStart.duration(to: .now)

            print(String(
                format: "collection %d: items=%d added=%d query=%.1fms move=%.1fms remove=%.1fms count=%d moved=%d removed=%d",
                collectionIndex,
                items.count,
                added.added,
                milliseconds(queryDuration),
                milliseconds(moveDuration),
                milliseconds(removeDuration),
                count,
                moved.count,
                removed
            ))
        }

        let countsStart = ContinuousClock.now
        let counts = try await database.fetchCollectionCounts()
        print(String(
            format: "collection counts: collections=%d query=%.1fms",
            counts.count,
            milliseconds(countsStart.duration(to: .now))
        ))
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
    }
}

private enum BenchmarkError: Error, LocalizedError {
    case noFolders
    case missingValue(String)
    case invalidValue(String, String)

    var errorDescription: String? {
        switch self {
        case .noFolders:
            return "フォルダが指定されていません"
        case .missingValue(let option):
            return "\(option) の値がありません"
        case .invalidValue(let option, let value):
            return "\(option) の値が不正です: \(value)"
        }
    }
}

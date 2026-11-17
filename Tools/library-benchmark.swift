import CoreGraphics
import Foundation
import GRDB
import ImageIO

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
        var benchmarkSorts = false
        var benchmarkP95 = false
        var enumerateOnly = false
        var collectionCount = 0
        var collectionSize = 0
        var seedImageCount = 0
        var seedVideoCount = 0
        var seedMetadataCount = 0
        var posterFolder: String?
        var zoomDecodeFolder: String?
        var createV1Schema = false
        var createV2Schema = false
        var createV4Schema = false
        var createV5Schema = false
        var migrateOnly = false
        var benchmarkMetadata = false
        var benchmarkSearch = false
        var repairCount = 0
        var purgeCount = 0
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

        if let posterFolder = options.posterFolder {
            do {
                try await runPosterBenchmark(
                    folder: URL(fileURLWithPath: posterFolder, isDirectory: true)
                )
            } catch {
                print("error: \(error)")
                exit(1)
            }
            return
        }

        if let zoomDecodeFolder = options.zoomDecodeFolder {
            runZoomDecodeBenchmark(
                folder: URL(fileURLWithPath: zoomDecodeFolder, isDirectory: true)
            )
            return
        }

        guard let dataRoot = ProcessInfo.processInfo.environment["MADOBE_DATA_ROOT"],
              !dataRoot.isEmpty else {
            print("error: MADOBE_DATA_ROOT is required")
            exit(1)
        }

        if options.createV1Schema || options.createV2Schema
            || options.createV4Schema || options.createV5Schema {
            do {
                try createDatabase(
                    schema: options.createV5Schema
                        ? .v5
                        : (options.createV4Schema
                            ? .v4
                            : (options.createV2Schema ? .v2 : .v1)),
                    seedImageCount: options.seedImageCount
                )
            } catch {
                print("error: \(error)")
                exit(1)
            }
            return
        }

        if options.repairCount > 0 {
            do {
                try await runRepairBenchmark(count: options.repairCount)
            } catch {
                print("error: \(error)")
                exit(1)
            }
            return
        }

        if options.purgeCount > 0 {
            do {
                try await runPurgeBenchmark(count: options.purgeCount)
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

            if options.seedVideoCount > 0 {
                let seeded = try await seedVideos(database, count: options.seedVideoCount)
                print("seeded videos: \(seeded)")
            }

            if options.seedMetadataCount > 0 {
                let seeded = try await seedMetadata(
                    database,
                    count: options.seedMetadataCount
                )
                print("seeded metadata: \(seeded)")
            }

            if options.benchmarkMetadata {
                try await runMetadataBenchmark(database)
            }

            if options.benchmarkSearch {
                try await runSearchBenchmark(database)
            }

            if options.benchmarkFilters {
                try await runFilterBenchmark(database)
            }

            if options.benchmarkSorts {
                try await runSortBenchmark(database)
            }

            if options.benchmarkP95 {
                try await runP95Benchmarks(database)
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

            case "--sorts":
                options.benchmarkSorts = true

            case "--p95":
                options.benchmarkP95 = true

            case "--repair":
                index += 1
                guard index < CommandLine.arguments.count,
                      let value = Int(CommandLine.arguments[index]),
                      value > 0 else {
                    throw BenchmarkError.missingValue("--repair")
                }
                options.repairCount = value

            case "--purge":
                index += 1
                guard index < CommandLine.arguments.count,
                      let value = Int(CommandLine.arguments[index]),
                      value > 0 else {
                    throw BenchmarkError.missingValue("--purge")
                }
                options.purgeCount = value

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

            case "--seed-videos":
                index += 1
                guard index < CommandLine.arguments.count,
                      let value = Int(CommandLine.arguments[index]),
                      value >= 0 else {
                    throw BenchmarkError.missingValue("--seed-videos")
                }
                options.seedVideoCount = value

            case "--posters":
                index += 1
                guard index < CommandLine.arguments.count else {
                    throw BenchmarkError.missingValue("--posters")
                }
                options.posterFolder = CommandLine.arguments[index]

            case "--zoom-decode":
                index += 1
                guard index < CommandLine.arguments.count else {
                    throw BenchmarkError.missingValue("--zoom-decode")
                }
                options.zoomDecodeFolder = CommandLine.arguments[index]

            case "--create-v1":
                options.createV1Schema = true

            case "--create-v2":
                options.createV2Schema = true

            case "--create-v4":
                options.createV4Schema = true

            case "--create-v5":
                options.createV5Schema = true

            case "--seed-metadata":
                index += 1
                guard index < CommandLine.arguments.count,
                      let value = Int(CommandLine.arguments[index]),
                      value >= 0 else {
                    throw BenchmarkError.missingValue("--seed-metadata")
                }
                options.seedMetadataCount = value

            case "--metadata":
                options.benchmarkMetadata = true

            case "--search":
                options.benchmarkSearch = true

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

        guard !options.folders.isEmpty
            || options.createV1Schema
            || options.createV2Schema
            || options.createV4Schema
            || options.createV5Schema
            || options.migrateOnly
            || options.seedMetadataCount > 0
            || options.seedVideoCount > 0
            || options.posterFolder != nil
            || options.zoomDecodeFolder != nil
            || options.benchmarkMetadata
            || options.benchmarkSearch
            || options.benchmarkFilters
            || options.benchmarkSorts
            || options.benchmarkP95
            || options.repairCount > 0
            || options.purgeCount > 0 else {
            throw BenchmarkError.noFolders
        }
        return options
    }

    private static func printUsage() {
        print("usage: MadobeBench [--walker bulk|enumerator|auto] [--concurrency N] [--force-missing] [--filters] [--sorts] [--p95] [--enumerate-only] [--collections N] [--collection-size M] [--seed-images N] [--seed-videos N] [--seed-metadata N] [--create-v1|--create-v2|--create-v4|--create-v5] [--posters <folder>] [--zoom-decode <folder>] [--metadata] [--search] [--migrate-only] [--repair N] [--purge N] <folder> [folder ...]")
        print("env: MADOBE_DATA_ROOT=/path/to/db-root")
    }

    private static func runP95Benchmarks(_ database: LibraryDatabase) async throws {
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
            _ = try await database.fetchItems(filter: entry.filter)
            var samples: [Double] = []
            for _ in 0..<30 {
                let start = ContinuousClock.now
                _ = try await database.fetchItems(filter: entry.filter)
                samples.append(milliseconds(start.duration(to: .now)))
            }
            let items = try await database.fetchItems(filter: entry.filter)
            let count = try await database.fetchCount(filter: entry.filter)
            samples.sort()
            print(String(
                format: "p95 filter %@: items=%d count=%d n=%d median=%.1fms p95=%.1fms max=%.1fms",
                entry.name,
                items.count,
                count,
                samples.count,
                samples[samples.count / 2],
                percentile(samples, 95),
                samples.last ?? 0
            ))
        }

        let queries: [(String, LibraryQuery)] = [
            ("prompt", LibraryQuery(searchText: "bench")),
            ("prompt2", LibraryQuery(searchText: "masterpiece")),
            ("model", LibraryQuery(model: "model-0")),
            ("seed", LibraryQuery(seed: 1_000)),
            ("lora", LibraryQuery(loraName: "lora-1")),
            ("rating4", LibraryQuery(minimumRating: 4)),
            ("combined", LibraryQuery(
                searchText: "bench",
                model: "model-0",
                minimumRating: 4
            )),
        ]

        for (name, query) in queries {
            _ = try await database.fetchItems(query: query)
            var samples: [Double] = []
            for _ in 0..<30 {
                let start = ContinuousClock.now
                _ = try await database.fetchItems(query: query)
                samples.append(milliseconds(start.duration(to: .now)))
            }
            let items = try await database.fetchItems(query: query)
            let count = try await database.fetchCount(query: query)
            samples.sort()
            print(String(
                format: "p95 search %@: items=%d count=%d n=%d median=%.1fms p95=%.1fms max=%.1fms",
                name,
                items.count,
                count,
                samples.count,
                samples[samples.count / 2],
                percentile(samples, 95),
                samples.last ?? 0
            ))
        }

        let sorts: [(name: String, order: LibrarySortOrder)] = [
            ("fileName", .fileName),
            ("addedAtDesc", .addedAt),
            ("addedAtAsc", .addedAtAscending),
            ("fileDateDesc", .fileDate),
            ("fileDateAsc", .fileDateAscending),
            ("rating", .rating),
        ]

        for entry in sorts {
            _ = try await database.fetchItems(filter: .all, sort: entry.order)
            var samples: [Double] = []
            for _ in 0..<30 {
                let start = ContinuousClock.now
                _ = try await database.fetchItems(filter: .all, sort: entry.order)
                samples.append(milliseconds(start.duration(to: .now)))
            }
            let items = try await database.fetchItems(filter: .all, sort: entry.order)
            samples.sort()
            print(String(
                format: "p95 sort %@: items=%d n=%d median=%.1fms p95=%.1fms max=%.1fms",
                entry.name,
                items.count,
                samples.count,
                samples[samples.count / 2],
                percentile(samples, 95),
                samples.last ?? 0
            ))
        }
    }

    private static func percentile(_ sortedValues: [Double], _ percentile: Double) -> Double {
        guard !sortedValues.isEmpty else { return 0 }
        let rank = Int(ceil(percentile / 100 * Double(sortedValues.count))) - 1
        return sortedValues[min(max(rank, 0), sortedValues.count - 1)]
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

    private static func runSortBenchmark(_ database: LibraryDatabase) async throws {
        let sorts: [(name: String, order: LibrarySortOrder)] = [
            ("fileName", .fileName),
            ("addedAtDesc", .addedAt),
            ("addedAtAsc", .addedAtAscending),
            ("fileDateDesc", .fileDate),
            ("fileDateAsc", .fileDateAscending),
            ("rating", .rating),
        ]

        for entry in sorts {
            let start = ContinuousClock.now
            let items = try await database.fetchItems(filter: .all, sort: entry.order)
            let elapsed = milliseconds(start.duration(to: .now))
            print("sort \(entry.name): items=\(items.count) query=\(String(format: "%.1f", elapsed))ms")
        }
    }

    private enum CreationSchema {
        case v1
        case v2
        case v4
        case v5

        var name: String {
            switch self {
            case .v1: return "v1"
            case .v2: return "v2"
            case .v4: return "v4"
            case .v5: return "v5"
            }
        }

        var migrator: DatabaseMigrator {
            switch self {
            case .v1: return Migrations.v1OnlyMigrator
            case .v2: return Migrations.v2OnlyMigrator
            case .v4: return Migrations.v4OnlyMigrator
            case .v5: return Migrations.v5OnlyMigrator
            }
        }
    }

    /// 移行計測用に、指定スキーマのDBと合成画像行を作る。
    private static func createDatabase(
        schema: CreationSchema,
        seedImageCount: Int
    ) throws {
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
        try schema.migrator.migrate(queue)

        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO folders (path, added_at) VALUES (?, ?)",
                arguments: ["/tmp/madobe-bench-\(schema.name)", ISO8601Timestamp.now()]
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
                    arguments: ["bench-\(schema.name)-\(index)", addedAt]
                )
                let imageID = db.lastInsertedRowID
                let fileName = String(format: "img%05d.png", index)
                let path = "/tmp/madobe-bench-\(schema.name)/\(fileName)"
                try fileStatement.execute(arguments: [
                    imageID, path, folderID, fileName,
                    Double(index), SortKey.make(from: path),
                ])
            }
        }
        try queue.close()

        print("created \(schema.name) database: images=\(seedImageCount) path=\(databaseURL.path)")
    }

    /// 検索計測用に、既存画像へ決定的なメタデータを直接入れる。
    private static func seedMetadata(
        _ database: LibraryDatabase,
        count: Int
    ) async throws -> Int {
        try await database.pool.write { db in
            let ids = try Int64.fetchAll(
                db,
                sql: "SELECT id FROM images ORDER BY id LIMIT ?",
                arguments: [count]
            )
            let statement = try db.makeStatement(sql: """
                UPDATE images
                SET prompt = ?, negative_prompt = ?, seed = ?, model = ?,
                    sampler = ?, steps = ?, cfg_scale = ?, loras = ?,
                    raw_parameters = ?, rating = ?, metadata_state = 1,
                    metadata_parser_version = ?
                WHERE id = ?
                """)
            for (index, id) in ids.enumerated() {
                let prompt = "bench prompt \(index), masterpiece, best quality"
                let raw = "\(prompt)\nSteps: 20, Sampler: Euler a, CFG scale: 7, Seed: \(1_000 + index), Model: model-\(index % 10)"
                try statement.execute(arguments: [
                    prompt,
                    "lowres, bad anatomy",
                    Int64(1_000 + index),
                    "model-\(index % 10)",
                    "Euler a",
                    20,
                    7.0,
                    LoraCoding.encode([
                        LoraEntry(name: "lora-\(index % 5)", weight: 0.8),
                    ]),
                    raw,
                    index % 6,
                    MetadataParserVersion.current,
                    id,
                ])
            }
            return ids.count
        }
    }

    private static func runMetadataBenchmark(_ database: LibraryDatabase) async throws {
        let before = try await database.fetchMetadataStateCounts()
        let folders = try await database.fetchFolders()
        let reachable = Set(folders.compactMap(\.id))
        let pending = try await database.fetchPendingMetadataCount(
            reachableFolderIDs: reachable
        )

        let start = ContinuousClock.now
        let engine = MetadataBackfillEngine(database: database, batchSize: 50)
        let stats = try await engine.run(reachableFolderIDs: reachable)
        let duration = start.duration(to: .now)
        let after = try await database.fetchMetadataStateCounts()

        print(String(
            format: "metadata: pendingBefore=%d processed=%d updated=%d skipped=%d duration=%.1fms",
            pending,
            stats.processed,
            stats.updated,
            stats.skipped,
            milliseconds(duration)
        ))
        print("metadata states before: \(formatStates(before))")
        print("metadata states after:  \(formatStates(after))")
    }

    private static func formatStates(_ counts: [MetadataState: Int]) -> String {
        MetadataState.allCases.map { state in
            "\(state)=\(counts[state] ?? 0)"
        }.joined(separator: " ")
    }

    private static func runSearchBenchmark(_ database: LibraryDatabase) async throws {
        let queries: [(String, LibraryQuery)] = [
            ("prompt", LibraryQuery(searchText: "bench")),
            ("prompt2", LibraryQuery(searchText: "masterpiece")),
            ("model", LibraryQuery(model: "model-0")),
            ("seed", LibraryQuery(seed: 1_000)),
            ("lora", LibraryQuery(loraName: "lora-1")),
            ("rating4", LibraryQuery(minimumRating: 4)),
            ("combined", LibraryQuery(
                searchText: "bench",
                model: "model-0",
                minimumRating: 4
            )),
        ]

        for (name, query) in queries {
            let start = ContinuousClock.now
            let items = try await database.fetchItems(query: query)
            let duration = start.duration(to: .now)
            let count = try await database.fetchCount(query: query)
            print(String(
                format: "search %@: items=%d count=%d query=%.1fms",
                name,
                items.count,
                count,
                milliseconds(duration)
            ))
        }

        let start = ContinuousClock.now
        let models = try await database.fetchModels()
        print(String(
            format: "search models: count=%d query=%.1fms",
            models.count,
            milliseconds(start.duration(to: .now))
        ))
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

    private static func seedVideos(
        _ database: LibraryDatabase,
        count: Int
    ) async throws -> Int {
        try await database.pool.write { db in
            let statement = try db.makeStatement(sql: """
                INSERT OR IGNORE INTO images
                  (sha256, width, height, format, media_type, duration_ms,
                   rating, is_favorite, added_at, view_count)
                VALUES (?, 1280, 720, 'mp4', 'video', 3000, 0, 0, ?, 0)
                """)
            let addedAt = ISO8601Timestamp.now()
            var inserted = 0
            for index in 0..<count {
                try statement.execute(arguments: ["bench-video-\(index)", addedAt])
                inserted += db.changesCount
            }
            return inserted
        }
    }

    private static func runPosterBenchmark(folder: URL) async throws {
        let urls = mp4Files(in: folder)
        print("posters: files=\(urls.count)")
        var timings: [Int: [Double]] = [:]

        for url in urls {
            let properties = await VideoPropertiesReader.read(url: url)
            let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

            for size in ThumbnailSize.allCases {
                let start = ContinuousClock.now
                let data = await VideoPosterGenerator.generateJPEG(
                    for: url,
                    longEdge: size.longEdge,
                    durationMS: properties?.durationMS
                )
                let elapsed = milliseconds(start.duration(to: .now))
                timings[size.longEdge, default: []].append(elapsed)

                print(String(
                    format: "poster: file=%@ bytesIn=%lld durationMs=%@ size=%d bytesOut=%d time=%.1fms",
                    url.lastPathComponent,
                    Int64(fileSize),
                    properties?.durationMS.map { String($0) } ?? "-",
                    size.longEdge,
                    data?.count ?? 0,
                    elapsed
                ))
            }
        }

        for size in ThumbnailSize.allCases {
            let values = (timings[size.longEdge] ?? []).sorted()
            guard !values.isEmpty else { continue }
            let median = values[values.count / 2]
            let total = values.reduce(0, +)
            print(String(
                format: "poster summary: size=%d count=%d median=%.1fms min=%.1fms max=%.1fms total=%.1fms",
                size.longEdge,
                values.count,
                median,
                values.first ?? 0,
                values.last ?? 0,
                total
            ))
        }
    }

    private static func runZoomDecodeBenchmark(folder: URL) {
        let urls = imageFiles(in: folder)
        print("zoom-decode: files=\(urls.count)")
        guard !urls.isEmpty else { return }

        let conditions: [(label: String, zoom: CGFloat?)] = [
            ("25%", 0.25),
            ("50%", 0.5),
            ("100%", 1),
        ]
        var timings: [String: [Double]] = [:]

        for url in urls {
            guard let pixelSize = imagePixelSize(url: url) else {
                print("zoom-decode file: \(url.lastPathComponent) skipped (no pixel size)")
                continue
            }
            let originalMax = max(pixelSize.width, pixelSize.height)
            print(String(
                format: "zoom-decode file: %@ pixels=%.0fx%.0f",
                url.lastPathComponent,
                pixelSize.width,
                pixelSize.height
            ))

            for condition in conditions {
                let maxPixelSize: Int? = {
                    guard let zoom = condition.zoom else { return nil }
                    guard zoom < 1 else { return nil }
                    let quantum: CGFloat = 128
                    return max(
                        Int(quantum),
                        Int((originalMax * zoom / quantum).rounded(.up)) * Int(quantum)
                    )
                }()

                var samples: [Double] = []
                for _ in 0..<20 {
                    let start = ContinuousClock.now
                    let decoded: DecodedImage?
                    if let maxPixelSize {
                        decoded = ImageDecoder.downsample(
                            url: url,
                            maxPixelSize: maxPixelSize
                        )
                    } else {
                        decoded = ImageDecoder.fullDecode(url: url)
                    }
                    let elapsed = milliseconds(start.duration(to: .now))
                    guard decoded != nil else {
                        print("zoom-decode: \(url.lastPathComponent) \(condition.label) failed")
                        break
                    }
                    samples.append(elapsed)
                    timings[condition.label, default: []].append(elapsed)
                }

                guard !samples.isEmpty else { continue }
                let median = samples.sorted()[samples.count / 2]
                print(String(
                    format: "zoom-decode: file=%@ condition=%@ maxPixel=%@ time=%.1fms",
                    url.lastPathComponent,
                    condition.label,
                    maxPixelSize.map(String.init) ?? "full",
                    median
                ))
            }
        }

        for condition in conditions {
            let values = (timings[condition.label] ?? []).sorted()
            guard !values.isEmpty else { continue }
            let median = values[values.count / 2]
            print(String(
                format: "zoom-decode summary: condition=%@ count=%d median=%.1fms p95=%.1fms min=%.1fms max=%.1fms",
                condition.label,
                values.count,
                median,
                percentile(values, 95),
                values.first ?? 0,
                values.last ?? 0
            ))
        }
    }

    private static func imageFiles(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let extensions: Set<String> = [
            "png", "jpg", "jpeg", "webp", "heic", "gif",
        ]
        var urls: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            guard extensions.contains(url.pathExtension.lowercased()) else {
                continue
            }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            urls.append(url)
        }
        urls.sort { $0.path < $1.path }
        return urls
    }

    private static func imagePixelSize(url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(
                source,
                0,
                nil
              ) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return CGSize(width: width, height: height)
    }

    private static func mp4Files(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var urls: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            guard url.pathExtension.lowercased() == "mp4" else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            urls.append(url)
        }
        urls.sort { $0.path < $1.path }
        return urls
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

    private static func runRepairBenchmark(count: Int) async throws {
        let openStart = ContinuousClock.now
        let database = try makeFreshDatabase()
        defer { try? database.pool.close() }
        print(String(
            format: "db open (fresh): %.1fms",
            milliseconds(openStart.duration(to: .now))
        ))

        let filesDirectory = DatabaseLocation.dataRootURL.appending(
            path: "repair-files",
            directoryHint: .isDirectory
        )
        try? FileManager.default.removeItem(at: filesDirectory)
        try FileManager.default.createDirectory(
            at: filesDirectory,
            withIntermediateDirectories: true
        )

        let fileStart = ContinuousClock.now
        for index in 0..<count {
            let path = filesDirectory.appending(
                path: String(format: "f%06d.png", index),
                directoryHint: .notDirectory
            ).path
            guard FileManager.default.createFile(atPath: path, contents: nil) else {
                throw BenchmarkError.invalidValue("--repair", "file creation failed")
            }
        }
        print(String(
            format: "repair files: count=%d create=%.1fms",
            count,
            milliseconds(fileStart.duration(to: .now))
        ))

        let addedAt = ISO8601Timestamp.now()
        let insertStart = ContinuousClock.now
        try await database.pool.write { db in
            let imageStatement = try db.makeStatement(sql: """
                INSERT INTO images
                  (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                VALUES (?, 10, 10, 'png', 0, 0, ?, 0)
                """)
            let fileStatement = try db.makeStatement(sql: """
                INSERT INTO image_files
                  (image_id, path, folder_id, file_name, size, mtime,
                   is_missing, sort_key, name_sort_key)
                VALUES (?, ?, NULL, ?, 1, 0, 1, ?, ?)
                """)

            for index in 0..<count {
                let fileName = String(format: "f%06d.png", index)
                try imageStatement.execute(arguments: [
                    "repair-\(index)", addedAt,
                ])
                let imageID = db.lastInsertedRowID
                let path = filesDirectory.appending(
                    path: fileName,
                    directoryHint: .notDirectory
                ).path
                try fileStatement.execute(arguments: [
                    imageID, path, fileName,
                    SortKey.make(from: path), SortKey.make(fromName: fileName),
                ])
            }
        }
        print(String(
            format: "repair rows: insert=%.1fms",
            milliseconds(insertStart.duration(to: .now))
        ))

        let start = ContinuousClock.now
        let engine = MissingRepairEngine(database: database, batchSize: 200)
        let stats = try await engine.run()
        print(String(
            format: "repair: checked=%d repaired=%d confirmedMissing=%d deferred=%d duration=%.1fms",
            stats.checked,
            stats.repaired,
            stats.confirmedMissing,
            stats.deferred,
            milliseconds(start.duration(to: .now))
        ))
    }

    private static func runPurgeBenchmark(count: Int) async throws {
        let openStart = ContinuousClock.now
        let database = try makeFreshDatabase()
        defer { try? database.pool.close() }
        print(String(
            format: "db open (fresh): %.1fms",
            milliseconds(openStart.duration(to: .now))
        ))

        let root = DatabaseLocation.dataRootURL.appending(
            path: "purge-root",
            directoryHint: .isDirectory
        )
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try await database.addFolder(path: root.path)
        let folderID = try requireID(folder.id)

        let liveCount = max(1, count / 10)
        let fileStart = ContinuousClock.now
        for index in 0..<liveCount {
            let path = root.appending(
                path: String(format: "live%06d.png", index),
                directoryHint: .notDirectory
            ).path
            try Data("image".utf8).write(to: URL(fileURLWithPath: path))
        }
        print(String(
            format: "purge live files: count=%d create=%.1fms",
            liveCount,
            milliseconds(fileStart.duration(to: .now))
        ))

        let addedAt = ISO8601Timestamp.now()
        let insertStart = ContinuousClock.now
        let imageIDs: [Int64] = try await database.pool.write { db -> [Int64] in
            var insertedIDs: [Int64] = []
            let imageStatement = try db.makeStatement(sql: """
                INSERT INTO images
                  (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                VALUES (?, 10, 10, 'png', 0, 0, ?, 0)
                """)
            let fileStatement = try db.makeStatement(sql: """
                INSERT INTO image_files
                  (image_id, path, folder_id, file_name, size, mtime,
                   is_missing, sort_key, name_sort_key)
                VALUES (?, ?, ?, ?, 1, 0, ?, ?, ?)
                """)

            for index in 0..<(count + liveCount) {
                let isMissing = index < count
                let fileName = isMissing
                    ? String(format: "missing%06d.png", index)
                    : String(format: "live%06d.png", index - count)
                let path = isMissing
                    ? root.appending(path: "gone/\(fileName)", directoryHint: .notDirectory).path
                    : root.appending(path: fileName, directoryHint: .notDirectory).path
                try imageStatement.execute(arguments: [
                    "purge-\(index)", addedAt,
                ])
                let imageID = db.lastInsertedRowID
                insertedIDs.append(imageID)
                try fileStatement.execute(arguments: [
                    imageID, path, folderID, fileName, isMissing ? 1 : 0,
                    SortKey.make(from: path), SortKey.make(fromName: fileName),
                ])
            }
            return insertedIDs
        }
        print(String(
            format: "purge rows: insert=%.1fms images=%d",
            milliseconds(insertStart.duration(to: .now)),
            imageIDs.count
        ))

        let collection = try await database.createCollection(name: "purge-bench")
        let collectionID = try requireID(collection.id)
        _ = try await database.addImages(imageIDs, toCollection: collectionID)

        let candidateStart = ContinuousClock.now
        let candidates = try await database.fetchMissingPurgeCandidates()
        print(String(
            format: "purge candidates: count=%d query=%.1fms",
            candidates.count,
            milliseconds(candidateStart.duration(to: .now))
        ))

        let planStart = ContinuousClock.now
        let plan = await MissingPurgePlanner.plan(
            candidates: candidates,
            folderPaths: [folderID: root.path]
        )
        print(String(
            format: "purge plan: targets=%d excludedPresent=%d excludedUnreachable=%d duration=%.1fms",
            plan.targets.count,
            plan.excludedPresent,
            plan.excludedUnreachable,
            milliseconds(planStart.duration(to: .now))
        ))

        let purgeStart = ContinuousClock.now
        let result = try await database.purgeMissingImages(plan.targets)
        print(String(
            format: "purge execute: deletedImages=%d deletedFiles=%d affectedCollections=%d duration=%.1fms",
            result.deletedImages,
            result.deletedFiles,
            result.affectedCollectionIDs.count,
            milliseconds(purgeStart.duration(to: .now))
        ))

        let remaining = try await database.pool.read { db -> (Int, Int, [Int]) in
            let images = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM images") ?? 0
            let items = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM collection_items") ?? 0
            let positions = try Int.fetchAll(
                db,
                sql: "SELECT position FROM collection_items WHERE collection_id = ? ORDER BY position",
                arguments: [collectionID]
            )
            return (images, items, positions)
        }
        let positionsMatch = remaining.2 == Array(0..<remaining.2.count)
        print("purge remaining: images=\(remaining.0) collectionItems=\(remaining.1) positionsContinuous=\(positionsMatch)")
    }

    private static func makeFreshDatabase() throws -> LibraryDatabase {
        let dataRoot = DatabaseLocation.dataRootURL
        try FileManager.default.createDirectory(
            at: dataRoot,
            withIntermediateDirectories: true
        )

        let databaseURL = DatabaseLocation.databaseURL
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(
                at: URL(fileURLWithPath: databaseURL.path + suffix)
            )
        }
        try? FileManager.default.removeItem(
            at: dataRoot.appending(
                path: DatabaseBackup.directoryName,
                directoryHint: .isDirectory
            )
        )
        return try LibraryDatabase(url: databaseURL)
    }

    private static func requireID(_ id: Int64?) throws -> Int64 {
        guard let id else {
            throw BenchmarkError.invalidValue("id", "missing")
        }
        return id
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

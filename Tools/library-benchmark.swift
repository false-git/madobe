import Foundation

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

        do {
            let database = try LibraryDatabase(url: DatabaseLocation.databaseURL)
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

            if options.benchmarkFilters {
                try await runFilterBenchmark(database)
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

            case "--help", "-h":
                printUsage()
                exit(0)

            default:
                options.folders.append(argument)
            }

            index += 1
        }

        guard !options.folders.isEmpty else {
            throw BenchmarkError.noFolders
        }
        return options
    }

    private static func printUsage() {
        print("usage: MadobeBench [--walker bulk|enumerator|auto] [--concurrency N] [--force-missing] [--filters] [--enumerate-only] <folder> [folder ...]")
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

import Foundation

// M2のスキャン性能確認用CLI。アプリ本体と同じ Database / Scanner 実装を使う。
//
// 使い方:
//   MADOBE_DATA_ROOT=/tmp/madobe-bench-db \
//     .build/MadobeBench /path/to/folder-a [/path/to/folder-b ...]
//
// 同じデータルートで再実行すると、差分スキャン（M2-3以降）の確認になる。

@main
struct LibraryBenchmark {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard !arguments.isEmpty else {
            print("usage: MadobeBench <folder> [folder ...]")
            print("env: MADOBE_DATA_ROOT=/path/to/db-root")
            exit(1)
        }

        guard let dataRoot = ProcessInfo.processInfo.environment["MADOBE_DATA_ROOT"],
              !dataRoot.isEmpty else {
            print("error: MADOBE_DATA_ROOT is required")
            exit(1)
        }

        do {
            let database = try LibraryDatabase(url: DatabaseLocation.databaseURL)
            var knownFolders = try await database.fetchFolders()

            for path in arguments {
                let normalized = PathNormalizer.folderPath(URL(fileURLWithPath: path, isDirectory: true))
                let folder: FolderRecord

                if let existing = knownFolders.first(where: { $0.path == normalized }) {
                    folder = existing
                } else {
                    folder = try await database.addFolder(path: path)
                    knownFolders.append(folder)
                }

                print("folder: \(folder.path)")
                let coordinator = ScanCoordinator(database: database)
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

                print("scan: files=\(summary.filesSeen) hashed=\(summary.filesHashed) images=+\(summary.insertedImages) files=+\(summary.insertedFiles) duplicates=\(summary.duplicateContents) skipped=\(summary.skippedExistingPaths) errors=\(summary.errorCount) cancelled=\(summary.cancelled)")
                print(String(
                    format: "  enumerate=%.1fms hashWork=%.1fms write=%.1fms total=%.1fms",
                    milliseconds(summary.enumerateDuration),
                    milliseconds(summary.hashWorkDuration),
                    milliseconds(summary.writeDuration),
                    milliseconds(summary.totalDuration)
                ))
            }

            try database.pool.close()
        } catch {
            print("error: \(error)")
            exit(1)
        }
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
    }
}

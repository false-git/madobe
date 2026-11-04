import CoreGraphics
import Foundation

// M1の性能確認用CLI。アプリ本体と同じ実装（FolderScanner / ThumbnailStore / ImageCache）を使う。
//
// 使い方:
//   swiftc -swift-version 6 -O \
//     -o .build/media-benchmark Settings/AppSettings.swift App/PerformanceLog.swift \
//     Scanner/FolderScanner.swift Scanner/FileFingerprint.swift \
//     Thumbnail/*.swift ImageCache/*.swift Tools/media-benchmark.swift
//   MADOBE_CACHE_ROOT=/tmp/madobe-bench-cache \
//     .build/media-benchmark /path/to/folder [limit] [maxPixelSize]

struct Stats {
    let name: String
    let count: Int
    let average: Double
    let p50: Double
    let p95: Double
    let max: Double
}

func makeStats(_ name: String, _ samples: [Double]) -> Stats {
    guard !samples.isEmpty else {
        return Stats(name: name, count: 0, average: 0, p50: 0, p95: 0, max: 0)
    }
    let sorted = samples.sorted()
    func percentile(_ p: Double) -> Double {
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[index]
    }
    return Stats(
        name: name,
        count: sorted.count,
        average: samples.reduce(0, +) / Double(samples.count),
        p50: percentile(0.50),
        p95: percentile(0.95),
        max: sorted.last ?? 0
    )
}

func printStats(_ stats: Stats) {
    guard stats.count > 0 else {
        print("\(stats.name): no samples")
        return
    }
    let line = String(
        format: "n=%4d avg=%8.1fms p50=%8.1fms p95=%8.1fms max=%8.1fms",
        stats.count,
        stats.average,
        stats.p50,
        stats.p95,
        stats.max
    )
    print("\(stats.name): \(line)")
}

@main
struct MediaBenchmark {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 2 else {
            print("usage: media-benchmark <folder> [limit] [maxPixelSize]")
            exit(1)
        }

        let folderURL = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let limit = arguments.count >= 3 ? (Int(arguments[2]) ?? Int.max) : Int.max
        let maxPixelSize = arguments.count >= 4 ? (Int(arguments[3]) ?? 1_600) : 1_600
        let clock = ContinuousClock()

        let scanStart = clock.now
        let allURLs = try FolderScanner.imageURLs(in: folderURL)
        let scanMilliseconds = PerformanceLog.milliseconds(scanStart.duration(to: clock.now))
        let urls = Array(allURLs.prefix(limit))

        print("folder: \(folderURL.path)")
        print("scan: \(allURLs.count) images in \(String(format: "%.1f", scanMilliseconds))ms (benchmarking \(urls.count))")

        guard !urls.isEmpty else {
            print("no images")
            exit(0)
        }

        // 1. サムネイルのコールド生成（並列8）
        let concurrency = 8
        let thumbnailStart = clock.now
        var thumbnailSamples: [Double] = []
        var thumbnailFailures = 0

        await withTaskGroup(of: (Bool, Double).self) { group in
            var nextIndex = 0

            for _ in 0..<min(concurrency, urls.count) {
                let url = urls[nextIndex]
                nextIndex += 1
                group.addTask {
                    let start = clock.now
                    let data = await ThumbnailStore.shared.thumbnailData(for: url, size: .small)
                    let milliseconds = PerformanceLog.milliseconds(start.duration(to: clock.now))
                    return (data != nil, milliseconds)
                }
            }

            while let (succeeded, milliseconds) = await group.next() {
                thumbnailSamples.append(milliseconds)
                if !succeeded { thumbnailFailures += 1 }

                if nextIndex < urls.count {
                    let url = urls[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let start = clock.now
                        let data = await ThumbnailStore.shared.thumbnailData(for: url, size: .small)
                        let milliseconds = PerformanceLog.milliseconds(start.duration(to: clock.now))
                        return (data != nil, milliseconds)
                    }
                }
            }
        }
        let thumbnailWallMilliseconds = PerformanceLog.milliseconds(thumbnailStart.duration(to: clock.now))
        print(String(
            format: "thumbnail cold: total=%.1fms failures=%d",
            thumbnailWallMilliseconds,
            thumbnailFailures
        ))
        printStats(makeStats("thumbnail cold (item)", thumbnailSamples))

        // 2. サムネイルのディスクキャッシュ読み（メモリを介さない）
        var diskSamples: [Double] = []
        for url in urls.prefix(200) {
            guard let fingerprint = FileFingerprint.make(for: url) else { continue }
            let start = clock.now
            _ = await ThumbnailDiskCache.shared.data(for: fingerprint, size: .small)
            diskSamples.append(PerformanceLog.milliseconds(start.duration(to: clock.now)))
        }
        printStats(makeStats("thumbnail disk read", diskSamples))

        // 3. ビューア用デコード（コールド、1枚ずつ）
        var decodeSamples: [Double] = []
        for url in urls.prefix(100) {
            let start = clock.now
            _ = ImageDecoder.downsample(url: url, maxPixelSize: maxPixelSize)
            decodeSamples.append(PerformanceLog.milliseconds(start.duration(to: clock.now)))
        }
        printStats(makeStats("viewer decode cold", decodeSamples))

        // 4. メモリキャッシュヒット（表示サイズ 1200x800 @2x、全体フィット）
        let displaySize = CGSize(width: 1_200, height: 800)
        let cacheSampleURLs = Array(urls.prefix(100))
        for url in cacheSampleURLs {
            _ = await ImageCache.shared.image(
                for: url,
                displaySize: displaySize,
                scale: 2,
                mode: .fit
            )
        }
        var cacheSamples: [Double] = []
        for url in cacheSampleURLs {
            let start = clock.now
            _ = await ImageCache.shared.image(
                for: url,
                displaySize: displaySize,
                scale: 2,
                mode: .fit
            )
            cacheSamples.append(PerformanceLog.milliseconds(start.duration(to: clock.now)))
        }
        printStats(makeStats("memory cache hit", cacheSamples))

        // 5. 先読み5枚を並列実行したときの所要時間（別解像度のキーでコールドにする）
        let prefetchSize = CGSize(width: 600, height: 400)
        let prefetchURLs = Array(urls.prefix(5))
        let prefetchStart = clock.now
        await ImageCache.shared.prefetch(
            prefetchURLs,
            displaySize: prefetchSize,
            scale: 2,
            mode: .fit
        )
        let prefetchMilliseconds = PerformanceLog.milliseconds(prefetchStart.duration(to: clock.now))
        print(String(format: "prefetch 5 concurrent: total=%.1fms", prefetchMilliseconds))

        var prefetchedNavigationSamples: [Double] = []
        for url in prefetchURLs {
            let start = clock.now
            _ = await ImageCache.shared.image(
                for: url,
                displaySize: prefetchSize,
                scale: 2,
                mode: .fit
            )
            prefetchedNavigationSamples.append(PerformanceLog.milliseconds(start.duration(to: clock.now)))
        }
        printStats(makeStats("navigation after prefetch", prefetchedNavigationSamples))

        print("done")
    }
}

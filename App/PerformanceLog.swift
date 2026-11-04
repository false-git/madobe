import Foundation
import os

/// SPEC §8.3 の受け入れ計測用。InstrumentsのPoints of Interestと`log stream`の両方で見られる。
/// 数値ログは `MADOBE_PERF=1` で起動したときだけ出す。
enum PerformanceLog {
    static let subsystem = "net.wizard-limit.madobe"
    static let signposter = OSSignposter(subsystem: subsystem, category: "performance")
    static let logger = Logger(subsystem: subsystem, category: "performance")
    static let isEnabled = ProcessInfo.processInfo.environment["MADOBE_PERF"] == "1"

    static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
    }
}

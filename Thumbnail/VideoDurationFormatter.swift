import Foundation

/// ミリ秒の再生時間をバッジ表示用の文字列にする。1秒未満は四捨五入する。
enum VideoDurationFormatter {
    static func string(milliseconds: Int64?) -> String? {
        guard let milliseconds, milliseconds >= 0 else { return nil }
        let totalSeconds = Int((Double(milliseconds) / 1_000).rounded())
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

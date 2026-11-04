import Foundation

/// DBに保存する日時の形式。固定幅のUTC ISO8601にして、文字列の辞書順を時刻順にする。
enum ISO8601Timestamp {
    static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    static func now() -> String {
        string(from: Date())
    }
}

import Foundation

/// ライブラリ内のメディア種別。ファイル行ではなく `images`（内容）の属性。
enum MediaType: String, Codable, CaseIterable, Sendable {
    case image
    case video
}

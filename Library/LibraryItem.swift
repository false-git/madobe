import Foundation

/// グリッド・ビューアに渡す画像1件。ファイル実体ではなく `images` の単位。
struct LibraryItem: Identifiable, Equatable, Sendable {
    var id: Int64 { imageID }

    let imageID: Int64
    let sha256: String
    let width: Int
    let height: Int
    let format: String
    let mediaType: MediaType
    let durationMS: Int64?
    var rating: Int
    var isFavorite: Bool
    let addedAt: String
    var lastViewedAt: String?
    var viewCount: Int

    /// 代表ファイル。生きたファイルがなければmissing行、実体がなければnil。
    let sourceFileID: Int64?
    let sourcePath: String?
    /// DBに保存されたファイル名。help表示でパスを再解析しないために使う。
    let sourceFileName: String?
    let sourceFolderID: Int64?
    let sourceSize: Int64?
    let sourceMTime: Double?

    /// 正常な走査で存在しなかった（確認済みの消失）。
    /// フォルダ未到達による「未確認」はM2-4で実行時状態として別に持つ。
    let isMissing: Bool

    /// `image_files` のうち `is_missing = 0` の行数。Finder表示の分岐に使う。
    let liveFileCount: Int

    /// ファイル行が0件になったときに記録した、最後に確認できたパス。
    /// ファイル行がある画像では nil。
    let lastSeenPath: String?
}

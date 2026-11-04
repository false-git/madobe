import Foundation

/// 1回の差分走査の範囲。
enum ScanScope: Sendable, Equatable {
    /// 登録フォルダ全体。missingはフォルダ全体で判定する。
    case folder(String)
    /// サブディレクトリ配下。missingは配下だけで判定する。
    case directory(String)
    /// 個別ファイル。missing判定はしない。
    case files([String])

    var isFullFolder: Bool {
        if case .folder = self { return true }
        return false
    }

    var path: String? {
        switch self {
        case .folder(let path), .directory(let path):
            return path
        case .files:
            return nil
        }
    }
}

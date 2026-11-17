import Foundation

/// パスの到達性判定。登録フォルダ外の行も、ボリュームルートが到達可能なときだけ
/// 「確認済みの不在」として扱えるようにする。
enum PathReachability {
    static func isReachableDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && FileManager.default.isReadableFile(atPath: path)
    }

    /// 未登録パスの到達性を、そのパスが属するボリュームルートで確認する。
    /// `/Volumes/<name>` はマウント中のときだけ到達可能とし、NAS未マウント時は false。
    static func hasReachableVolumeRoot(for path: String) -> Bool {
        let components = URL(fileURLWithPath: path, isDirectory: false).pathComponents
        if components.count >= 3,
           components[0] == "/",
           components[1] == "Volumes" {
            return isReachableDirectory("/Volumes/\(components[2])")
        }
        return isReachableDirectory("/")
    }
}

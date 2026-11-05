import Foundation

struct MissingPurgePlan: Sendable, Equatable {
    var targets: [MissingPurgeTarget] = []
    var presentPaths: [String] = []
    var excludedUnreachable = 0
    var excludedPresent = 0
    var candidateCount = 0

    var isEmpty: Bool { targets.isEmpty }
}

enum MissingPurgeState: Equatable, Sendable {
    case idle
    case preparing
    case ready(MissingPurgePlan)
    case executing
    case failed(String)
}

enum MissingPurgePlanner {
    /// 実行直前に、各パスの実在と親ディレクトリの到達性を再確認する。
    /// 実ファイルがある画像は対象から外して `presentPaths` に返す。
    static func plan(
        candidates: [MissingPurgeCandidate],
        folderPaths: [Int64: String]
    ) async -> MissingPurgePlan {
        await Task.detached(priority: .utility) {
            var plan = MissingPurgePlan(candidateCount: candidates.count)
            var rootCache: [String: Bool] = [:]

            for candidate in candidates {
                if candidate.files.isEmpty {
                    plan.targets.append(MissingPurgeTarget(
                        imageID: candidate.imageID,
                        sha256: candidate.sha256
                    ))
                    continue
                }

                var hasPresent = false
                var hasUnreachable = false
                var hasConfirmedAbsent = false

                for file in candidate.files {
                    let url = URL(fileURLWithPath: file.path, isDirectory: false)
                    var isDirectory: ObjCBool = false
                    let exists = FileManager.default.fileExists(
                        atPath: file.path,
                        isDirectory: &isDirectory
                    )

                    if exists {
                        if isDirectory.boolValue {
                            // ファイルパスがディレクトリに置き換わっている場合は
                            // 安全側に倒して対象外にする。
                            hasUnreachable = true
                        } else {
                            hasPresent = true
                            plan.presentPaths.append(file.path)
                        }
                        continue
                    }

                    let parentURL = url.deletingLastPathComponent()
                    if Self.isReachableDirectory(parentURL.path) {
                        hasConfirmedAbsent = true
                        continue
                    }

                    // 登録フォルダのルートが到達可能なら、親ディレクトリの欠落も
                    // 「確認済みの不在」として扱う。
                    if let folderID = file.folderID,
                       let rootPath = folderPaths[folderID] {
                        let usable: Bool
                        if let cached = rootCache[rootPath] {
                            usable = cached
                        } else {
                            usable = Self.isReachableDirectory(rootPath)
                            rootCache[rootPath] = usable
                        }
                        if usable {
                            hasConfirmedAbsent = true
                            continue
                        }
                        hasUnreachable = true
                        continue
                    }

                    // 未登録ファイルでも、ローカルボリュームやマウント中の
                    // /Volumes/<name> が到達可能なら、親ディレクトリの欠落は
                    // 確認済みの不在として扱う。NAS未マウント時は除外される。
                    if file.folderID == nil,
                       Self.hasReachableVolumeRoot(for: file.path) {
                        hasConfirmedAbsent = true
                        continue
                    }

                    hasUnreachable = true
                }

                if hasPresent {
                    plan.excludedPresent += 1
                } else if hasUnreachable {
                    plan.excludedUnreachable += 1
                } else if hasConfirmedAbsent {
                    plan.targets.append(MissingPurgeTarget(
                        imageID: candidate.imageID,
                        sha256: candidate.sha256
                    ))
                }
            }

            return plan
        }.value
    }

    private static func isReachableDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && FileManager.default.isReadableFile(atPath: path)
    }

    /// 未登録パスの到達性を、そのパスが属するボリュームルートで確認する。
    /// `/Volumes/<name>` はマウント中のときだけ到達可能とし、NAS未マウント時は false。
    private static func hasReachableVolumeRoot(for path: String) -> Bool {
        let components = URL(fileURLWithPath: path, isDirectory: false).pathComponents
        if components.count >= 3,
           components[0] == "/",
           components[1] == "Volumes" {
            return isReachableDirectory("/Volumes/\(components[2])")
        }
        return isReachableDirectory("/")
    }
}

import AppKit
import Foundation
import Observation

/// M1 のフォルダ直読み。M2 で DB ベースのスキャナに置き換える。
@MainActor
@Observable
final class FolderImageSource {
    private(set) var folderURL: URL?
    private(set) var imageURLs: [URL] = []
    private(set) var errorMessage: String?

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "開く"
        panel.message = "画像を含むフォルダを選択"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func open(_ url: URL) {
        folderURL = url

        do {
            imageURLs = try Self.imageURLs(in: url)
            errorMessage = nil
        } catch {
            imageURLs = []
            errorMessage = error.localizedDescription
        }
    }

    nonisolated private static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "gif",
    ]

    nonisolated private static func imageURLs(in folder: URL) throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var urls: [URL] = []
        for case let url as URL in enumerator {
            guard supportedExtensions.contains(url.pathExtension.lowercased()) else { continue }
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            urls.append(url)
        }

        return urls.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }
}

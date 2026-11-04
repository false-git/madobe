import AppKit
import Foundation
import Observation

/// メインウィンドウの状態。M1ではフォルダ直読み、M2でDBベースに置き換える。
@MainActor
@Observable
final class BrowserState {
    private(set) var folderURL: URL?
    private(set) var imageURLs: [URL] = []
    private(set) var errorMessage: String?
    private(set) var isLoading = false

    var cellWidth: Double {
        didSet {
            let clamped = Self.clampCellWidth(cellWidth)
            if clamped != cellWidth {
                cellWidth = clamped
                return
            }
            UserDefaults.standard.set(cellWidth, forKey: AppSettings.gridCellWidthKey)
        }
    }

    init() {
        let stored = UserDefaults.standard.double(forKey: AppSettings.gridCellWidthKey)
        cellWidth = stored == 0
            ? AppSettings.defaultGridCellWidth
            : Self.clampCellWidth(stored)
    }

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
        imageURLs = []
        errorMessage = nil
        isLoading = true

        Task {
            do {
                let urls = try await Task.detached(priority: .userInitiated) {
                    try FolderScanner.imageURLs(in: url)
                }.value

                guard folderURL == url else { return }
                imageURLs = urls
                isLoading = false
            } catch {
                guard folderURL == url else { return }
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    func setCellWidth(_ width: Double) {
        cellWidth = Self.clampCellWidth(width)
    }

    func increaseGridSize() {
        setCellWidth(cellWidth + AppSettings.gridCellWidthStep)
    }

    func decreaseGridSize() {
        setCellWidth(cellWidth - AppSettings.gridCellWidthStep)
    }

    private static func clampCellWidth(_ width: Double) -> Double {
        min(max(width, AppSettings.minGridCellWidth), AppSettings.maxGridCellWidth)
    }
}

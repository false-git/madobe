import AppKit
import SwiftUI

struct ViewerWindow: View {
    @Environment(BrowserState.self) private var browser
    @Environment(ViewerState.self) private var viewer
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var image: NSImage?
    @State private var imagePixelSize: CGSize?
    @State private var isLoading = false

    private var currentIndex: Int? {
        guard !browser.imageURLs.isEmpty else { return nil }
        return min(max(viewer.index, 0), browser.imageURLs.count - 1)
    }

    private var currentURL: URL? {
        guard let currentIndex else { return nil }
        return browser.imageURLs[currentIndex]
    }

    private struct LoadRequest: Equatable {
        let url: URL?
        let width: Int
        let height: Int
        let scale: CGFloat
        let mode: ImageDisplayMode
    }

    private func loadRequest(for size: CGSize) -> LoadRequest {
        let quantum = AppSettings.viewerResizeQuantumPoints
        let width = max(1, Int((size.width / quantum).rounded(.up)) * Int(quantum))
        let height = max(1, Int((size.height / quantum).rounded(.up)) * Int(quantum))
        return LoadRequest(
            url: currentURL,
            width: width,
            height: height,
            scale: displayScale,
            mode: viewer.mode
        )
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                content(size: proxy.size)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                if viewer.showsOverlay {
                    topBar
                }
            }
            .overlay(alignment: .bottom) {
                if viewer.showsOverlay {
                    bottomBar
                }
            }
            .overlay {
                KeyEventView(onKeyDown: handleKey)
            }
            .task(id: loadRequest(for: proxy.size)) {
                await load(request: loadRequest(for: proxy.size))
            }
        }
        .frame(minWidth: 480, minHeight: 320)
        .preferredColorScheme(.dark)
        .onChange(of: browser.imageURLs) { _, urls in
            viewer.index = urls.isEmpty ? 0 : min(viewer.index, urls.count - 1)
        }
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        if let image {
            imageView(image, in: size)
        } else if isLoading {
            ProgressView()
                .controlSize(.large)
        } else if currentURL != nil {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                Text("画像を読み込めません")
            }
            .foregroundStyle(.white.opacity(0.8))
        } else {
            Text("表示する画像がありません")
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    @ViewBuilder
    private func imageView(_ image: NSImage, in size: CGSize) -> some View {
        switch viewer.mode {
        case .fit:
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .width:
            ScrollView(.vertical) {
                let height = size.width / max(image.size.width / max(image.size.height, 1), 0.0001)
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: height)
            }

        case .actualSize:
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: image.size.width, height: image.size.height)
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            if let currentIndex {
                Text("\(currentIndex + 1) / \(browser.imageURLs.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
            }

            Spacer()

            Picker(
                "表示モード",
                selection: Binding(
                    get: { viewer.mode },
                    set: { viewer.mode = $0 }
                )
            ) {
                ForEach(ImageDisplayMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            Text(currentURL?.lastPathComponent ?? "")
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.white)

            Spacer()

            if let imagePixelSize {
                Text("\(Int(imagePixelSize.width)) × \(Int(imagePixelSize.height))")
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    @MainActor
    private func load(request: LoadRequest) async {
        guard let url = request.url else {
            image = nil
            imagePixelSize = nil
            isLoading = false
            return
        }

        if image == nil {
            isLoading = true
        }

        let decoded = await ImageCache.shared.image(
            for: url,
            displaySize: CGSize(width: request.width, height: request.height),
            scale: request.scale,
            mode: request.mode
        )

        guard !Task.isCancelled else { return }

        if let decoded {
            image = NSImage(
                cgImage: decoded.cgImage,
                size: CGSize(
                    width: decoded.pixelSize.width / request.scale,
                    height: decoded.pixelSize.height / request.scale
                )
            )
            imagePixelSize = decoded.pixelSize
        } else {
            image = nil
            imagePixelSize = nil
        }
        isLoading = false

        await prefetch(around: request)
    }

    private func prefetch(around request: LoadRequest) async {
        // 原寸モードはフルデコードになるため先読みしない。
        guard request.mode != .actualSize, let index = currentIndex else { return }

        let urls = browser.imageURLs
        var offsets = Array(1...AppSettings.prefetchForwardCount)
        offsets += Array(1...AppSettings.prefetchBackwardCount).map { -$0 }

        for offset in offsets {
            guard !Task.isCancelled else { return }
            let targetIndex = index + offset
            guard urls.indices.contains(targetIndex) else { continue }

            _ = await ImageCache.shared.image(
                for: urls[targetIndex],
                displaySize: CGSize(width: request.width, height: request.height),
                scale: request.scale,
                mode: request.mode,
                priority: .utility
            )
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 123: // ←
            step(-1)
            return true
        case 124: // →
            step(1)
            return true
        case 53: // Esc
            dismissWindow(id: "viewer")
            return true
        default:
            break
        }

        guard let characters = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        switch characters {
        case "j":
            step(1)
            return true
        case "k":
            step(-1)
            return true
        case "i":
            viewer.showsOverlay.toggle()
            return true
        case "f", "0", "1", "2", "3", "4", "5":
            // お気に入り・★はM2。M1ではキーだけ消費する。
            return true
        default:
            return false
        }
    }

    private func step(_ delta: Int) {
        guard !browser.imageURLs.isEmpty else { return }
        let next = min(max(viewer.index + delta, 0), browser.imageURLs.count - 1)
        guard next != viewer.index else { return }
        viewer.index = next
    }
}

extension ImageDisplayMode {
    var label: String {
        switch self {
        case .fit:
            return "全体"
        case .width:
            return "幅"
        case .actualSize:
            return "原寸"
        }
    }
}

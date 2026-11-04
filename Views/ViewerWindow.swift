import AppKit
import SwiftUI
import os

struct ViewerWindow: View {
    @Environment(BrowserState.self) private var browser
    @Environment(ViewerState.self) private var viewer
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var image: NSImage?
    @State private var imagePixelSize: CGSize?
    @State private var isLoading = false
    @State private var navigationStart: ContinuousClock.Instant?
    @State private var navigationInterval: OSSignpostIntervalState?
    @State private var isFullScreen = false
    @State private var modeBeforeFullScreen: ImageDisplayMode?
    @State private var showsOverlayBeforeFullScreen: Bool?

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
            .background {
                WindowFullScreenObserver(isFullScreen: $isFullScreen)
            }
            .overlay(alignment: .top) {
                if viewer.showsOverlay && !isFullScreen {
                    topBar
                }
            }
            .overlay(alignment: .bottom) {
                if viewer.showsOverlay && !isFullScreen {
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
        .onChange(of: isFullScreen) { _, fullScreen in
            if fullScreen {
                // フルスクリーン中は画像だけを見せる。解除時に元へ戻すため状態を保存する。
                modeBeforeFullScreen = viewer.mode
                showsOverlayBeforeFullScreen = viewer.showsOverlay
                viewer.mode = .fit
                viewer.showsOverlay = false
            } else {
                if let modeBeforeFullScreen {
                    viewer.mode = modeBeforeFullScreen
                }
                if let showsOverlayBeforeFullScreen {
                    viewer.showsOverlay = showsOverlayBeforeFullScreen
                }
                modeBeforeFullScreen = nil
                showsOverlayBeforeFullScreen = nil
            }
        }
        .onDisappear {
            finishNavigationMeasurement(url: nil)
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

            Button {
                NSApp.keyWindow?.toggleFullScreen(nil)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.white.opacity(0.85))
            .help("フルスクリーン (⌃⌘F)")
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

        finishNavigationMeasurement(url: url)

        await prefetch(around: request)
    }

    private func prefetch(around request: LoadRequest) async {
        // 原寸モードはフルデコードになるため先読みしない。
        guard request.mode != .actualSize, let index = currentIndex else { return }

        let urls = browser.imageURLs
        let displaySize = CGSize(width: request.width, height: request.height)

        let forwardURLs = (1...AppSettings.prefetchForwardCount).compactMap { offset -> URL? in
            let targetIndex = index + offset
            return urls.indices.contains(targetIndex) ? urls[targetIndex] : nil
        }
        await ImageCache.shared.prefetch(
            forwardURLs,
            displaySize: displaySize,
            scale: request.scale,
            mode: request.mode
        )

        guard !Task.isCancelled else { return }

        let backwardURLs = (1...AppSettings.prefetchBackwardCount).compactMap { offset -> URL? in
            let targetIndex = index - offset
            return urls.indices.contains(targetIndex) ? urls[targetIndex] : nil
        }
        await ImageCache.shared.prefetch(
            backwardURLs,
            displaySize: displaySize,
            scale: request.scale,
            mode: request.mode
        )
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // ⌃⌘F: ウィンドウのフルスクリーン切替。キーを消費している間に
        // 標準メニューのショートカットへ届かなくなるため、ここで処理する。
        if event.keyCode == 3,
           modifiers.contains(.control),
           modifiers.contains(.command),
           !modifiers.contains(.option) {
            NSApp.keyWindow?.toggleFullScreen(nil)
            return true
        }

        switch event.keyCode {
        case 123: // ←
            step(-1)
            return true
        case 124: // →
            step(1)
            return true
        case 53: // Esc
            if isFullScreen {
                // フルスクリーン中はウィンドウを閉じず、全画面を解除する。
                NSApp.keyWindow?.toggleFullScreen(nil)
            } else {
                dismissWindow(id: "viewer")
            }
            return true
        default:
            break
        }

        guard let characters = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        // ⌘・⌃・⌥ 付きの文字キーはメニューなどへ渡す。
        guard modifiers.isDisjoint(with: [.command, .control, .option]) else {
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

        beginNavigationMeasurement()
        viewer.index = next
    }

    private func beginNavigationMeasurement() {
        if let navigationInterval {
            PerformanceLog.signposter.endInterval("viewer.navigation", navigationInterval)
        }
        navigationStart = .now
        navigationInterval = PerformanceLog.signposter.beginInterval("viewer.navigation")
    }

    private func finishNavigationMeasurement(url: URL?) {
        if let navigationStart, PerformanceLog.isEnabled {
            let milliseconds = PerformanceLog.milliseconds(navigationStart.duration(to: .now))
            PerformanceLog.logger.info(
                "viewer.navigation \(milliseconds, privacy: .public)ms \(url?.lastPathComponent ?? "-", privacy: .public)"
            )
        }
        navigationStart = nil

        if let interval = navigationInterval {
            PerformanceLog.signposter.endInterval("viewer.navigation", interval)
            navigationInterval = nil
        }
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

import AppKit
import SwiftUI
import os

struct ViewerWindow: View {
    @Environment(LibraryStore.self) private var library
    @Environment(ViewerState.self) private var viewer
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var image: NSImage?
    @State private var isLoading = false
    @State private var navigationStart: ContinuousClock.Instant?
    @State private var navigationInterval: OSSignpostIntervalState?
    @State private var isFullScreen = false
    @State private var modeBeforeFullScreen: ImageDisplayMode?
    @State private var showsOverlayBeforeFullScreen: Bool?
    @State private var showsTagEditor = false
    @State private var showsCollectionPicker = false
    @State private var viewTask: Task<Void, Never>?
    @State private var pendingViewImageID: Int64?
    @State private var recordedImageID: Int64?

    private var currentIndex: Int? {
        guard let currentImageID = viewer.currentImageID else { return nil }
        return library.items.firstIndex(where: { $0.id == currentImageID })
    }

    private var currentItem: LibraryItem? {
        guard let currentIndex else { return nil }
        return library.items[currentIndex]
    }

    private struct LoadRequest: Equatable {
        let imageID: Int64?
        let identity: String
        let sourcePath: String?
        let pixelWidth: Int
        let pixelHeight: Int
        let width: Int
        let height: Int
        let scale: CGFloat
        let mode: ImageDisplayMode
        let sourceAvailable: Bool?
    }

    private func loadRequest(for size: CGSize) -> LoadRequest {
        let quantum = AppSettings.viewerResizeQuantumPoints
        let width = max(1, Int((size.width / quantum).rounded(.up)) * Int(quantum))
        let height = max(1, Int((size.height / quantum).rounded(.up)) * Int(quantum))
        let item = currentItem
        return LoadRequest(
            imageID: item?.id,
            identity: item?.sha256 ?? "",
            sourcePath: item?.sourcePath,
            pixelWidth: item?.width ?? 0,
            pixelHeight: item?.height ?? 0,
            width: width,
            height: height,
            scale: displayScale,
            mode: viewer.mode,
            sourceAvailable: item.map { library.isSourceAvailable($0) }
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
        .sheet(isPresented: $showsTagEditor) {
            if let item = currentItem {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("タグ")
                            .font(.headline)
                        Spacer()
                        Button("閉じる") {
                            showsTagEditor = false
                        }
                    }

                    TagEditorView(
                        imageID: item.imageID,
                        focusTrigger: 0,
                        autoFocus: true
                    )
                }
                .padding(16)
                .frame(width: 340)
            }
        }
        .sheet(isPresented: $showsCollectionPicker) {
            if let item = currentItem {
                CollectionPickerView(imageIDs: [item.imageID])
            }
        }
        .onAppear {
            if viewer.currentImageID == nil {
                viewer.currentImageID = library.items.first?.id
            }
        }
        .onChange(of: viewer.currentImageID) { _, _ in
            viewTask?.cancel()
            viewTask = nil
            pendingViewImageID = nil
            recordedImageID = nil
        }
        .onChange(of: library.items) { _, items in
            guard !items.isEmpty else {
                viewer.currentImageID = nil
                return
            }
            if let currentImageID = viewer.currentImageID,
               items.contains(where: { $0.id == currentImageID }) {
                return
            }
            viewer.currentImageID = items.first?.id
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
            viewTask?.cancel()
            viewTask = nil
            pendingViewImageID = nil
            recordedImageID = nil
            finishNavigationMeasurement(item: nil)
        }
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        if let image {
            imageView(image, in: size)
        } else if isLoading {
            ProgressView()
                .controlSize(.large)
        } else if let item = currentItem {
            let sourceAvailable = library.isSourceAvailable(item)
            VStack(spacing: 12) {
                Image(systemName: item.isMissing
                    ? "photo.badge.exclamationmark"
                    : (sourceAvailable ? "exclamationmark.triangle" : "wifi.slash"))
                    .font(.largeTitle)
                Text(item.isMissing
                    ? "画像の実体がありません"
                    : (sourceAvailable ? "画像を読み込めません" : "画像のフォルダに接続できません"))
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
                Text("\(currentIndex + 1) / \(library.items.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
            }

            if let item = currentItem {
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        Image(systemName: star <= item.rating ? "star.fill" : "star")
                            .foregroundStyle(
                                star <= item.rating
                                    ? Color.yellow
                                    : Color.white.opacity(0.35)
                            )
                    }
                    if item.isFavorite {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(Color.pink)
                            .padding(.leading, 4)
                    }
                }
                .font(.caption)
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
            Text(fileName(for: currentItem))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.white)

            Spacer()

            if let item = currentItem {
                Text("\(item.width) × \(item.height)")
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
        guard let item = currentItem else {
            image = nil
            isLoading = false
            return
        }

        if image == nil {
            isLoading = true
        }

        let imageRequest = ImageRequest(
            identity: item.sha256,
            sourceURL: library.sourceURL(for: item),
            pixelSize: CGSize(width: item.width, height: item.height)
        )

        let decoded = await ImageCache.shared.image(
            for: imageRequest,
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
        } else {
            image = nil
        }
        isLoading = false

        scheduleViewRecording(for: item)
        finishNavigationMeasurement(item: item)

        await prefetch(around: request)
    }

    private func scheduleViewRecording(for item: LibraryItem) {
        guard image != nil,
              recordedImageID != item.imageID,
              pendingViewImageID != item.imageID else {
            return
        }

        pendingViewImageID = item.imageID
        let imageID = item.imageID

        viewTask = library.scheduleViewRecording(imageID: imageID) { recordedID in
            if pendingViewImageID == recordedID {
                pendingViewImageID = nil
            }
            recordedImageID = recordedID
        }
    }

    private func prefetch(around request: LoadRequest) async {
        // 原寸モードはフルデコードになるため先読みしない。
        guard request.mode != .actualSize, let index = currentIndex else { return }

        let displaySize = CGSize(width: request.width, height: request.height)

        let forwardRequests = (1...AppSettings.prefetchForwardCount).compactMap { offset -> ImageRequest? in
            let targetIndex = index + offset
            guard library.items.indices.contains(targetIndex) else { return nil }
            return imageRequest(for: library.items[targetIndex])
        }
        await ImageCache.shared.prefetch(
            forwardRequests,
            displaySize: displaySize,
            scale: request.scale,
            mode: request.mode
        )

        guard !Task.isCancelled else { return }

        let backwardRequests = (1...AppSettings.prefetchBackwardCount).compactMap { offset -> ImageRequest? in
            let targetIndex = index - offset
            guard library.items.indices.contains(targetIndex) else { return nil }
            return imageRequest(for: library.items[targetIndex])
        }
        await ImageCache.shared.prefetch(
            backwardRequests,
            displaySize: displaySize,
            scale: request.scale,
            mode: request.mode
        )
    }

    private func imageRequest(for item: LibraryItem) -> ImageRequest? {
        guard library.isSourceAvailable(item) else { return nil }
        return ImageRequest(
            identity: item.sha256,
            sourceURL: library.sourceURL(for: item),
            pixelSize: CGSize(width: item.width, height: item.height)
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
        case "f":
            if let item = currentItem {
                Task { await library.toggleFavorite(for: item.imageID) }
            }
            return true
        case "0", "1", "2", "3", "4", "5":
            if let item = currentItem, let rating = Int(characters) {
                Task { await library.setRating(rating, for: item.imageID) }
            }
            return true
        case "t":
            if currentItem != nil {
                showsTagEditor = true
                return true
            }
            return false
        case "c":
            if currentItem != nil {
                showsCollectionPicker = true
                return true
            }
            return false
        default:
            return false
        }
    }

    private func step(_ delta: Int) {
        guard let currentIndex else { return }
        let next = min(max(currentIndex + delta, 0), library.items.count - 1)
        guard next != currentIndex else { return }

        beginNavigationMeasurement()
        viewer.currentImageID = library.items[next].id
    }

    private func beginNavigationMeasurement() {
        if let navigationInterval {
            PerformanceLog.signposter.endInterval("viewer.navigation", navigationInterval)
        }
        navigationStart = .now
        navigationInterval = PerformanceLog.signposter.beginInterval("viewer.navigation")
    }

    private func finishNavigationMeasurement(item: LibraryItem?) {
        if let navigationStart, PerformanceLog.isEnabled {
            let milliseconds = PerformanceLog.milliseconds(navigationStart.duration(to: .now))
            PerformanceLog.logger.info(
                "viewer.navigation \(milliseconds, privacy: .public)ms \(fileName(for: item), privacy: .public)"
            )
        }
        navigationStart = nil

        if let interval = navigationInterval {
            PerformanceLog.signposter.endInterval("viewer.navigation", interval)
            navigationInterval = nil
        }
    }

    private func fileName(for item: LibraryItem?) -> String {
        guard let item, let path = item.sourcePath else { return "-" }
        return URL(fileURLWithPath: path).lastPathComponent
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

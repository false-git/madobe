import AppKit
import SwiftUI
import os

struct ViewerWindow: View {
    @Environment(LibraryStore.self) private var library
    @Environment(ViewerState.self) private var viewer
    @Environment(SlideshowController.self) private var slideshow
    @Environment(KeyboardHelpState.self) private var keyboardHelp
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var windowNumber = 0

    @State private var image: NSImage?
    @State private var video = VideoPlaybackController()
    @State private var metadata: ImageMetadataRecord?
    @State private var isLoading = false
    @State private var navigationStart: ContinuousClock.Instant?
    @State private var navigationInterval: OSSignpostIntervalState?
    @State private var isFullScreen = false
    @State private var modeBeforeFullScreen: ImageDisplayMode?
    @State private var showsOverlayBeforeFullScreen: Bool?
    @State private var showsFullScreenVideoControls = false
    @State private var fullScreenControlsHideTask: Task<Void, Never>?
    @State private var loopBeforeSlideshow: Bool?
    @State private var showsTagEditor = false
    @State private var showsCollectionPicker = false
    @State private var viewTask: Task<Void, Never>?
    @State private var pendingViewImageID: Int64?
    @State private var recordedImageID: Int64?
    @State private var zoomDecodeTask: Task<Void, Never>?
    @State private var zoomDecodeGeneration = 0

    /// スライドショー中は再生順、停止中はグリッドの表示順を使う。
    /// 添字アクセスは毎回作らず、必要なときだけ `orderedPlaybackItems` を作る。
    private var playbackItemCount: Int {
        if slideshow.isActive, !slideshow.sequence.isEmpty {
            return slideshow.sequence.count
        }
        return library.items.count
    }

    private var orderedPlaybackItems: [LibraryItem] {
        guard slideshow.isActive, !slideshow.sequence.isEmpty else {
            return library.items
        }
        let itemsByID = Dictionary(
            uniqueKeysWithValues: library.items.map { ($0.id, $0) }
        )
        return slideshow.sequence.compactMap { itemsByID[$0] }
    }

    private var currentIndex: Int? {
        guard let currentImageID = viewer.currentImageID else { return nil }

        if slideshow.isActive, !slideshow.sequence.isEmpty {
            if slideshow.currentImageID == currentImageID {
                return slideshow.currentIndex
            }
            return slideshow.sequence.firstIndex(of: currentImageID)
        }

        return library.items.firstIndex(where: { $0.id == currentImageID })
    }

    private var currentItem: LibraryItem? {
        guard let currentImageID = viewer.currentImageID else { return nil }
        return library.items.first(where: { $0.id == currentImageID })
    }

    private var finderRevealAction: FinderRevealAction {
        guard let currentImageID = viewer.currentImageID else { return .disabled }
        return library.finderRevealAction(for: [currentImageID])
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
        let freeZoomActive: Bool
    }

    private struct VideoLoadRequest: Equatable {
        let imageID: Int64?
        let mediaType: MediaType
        let sourcePath: String?
        let sourceAvailable: Bool
    }

    private var videoLoadRequest: VideoLoadRequest {
        let item = currentItem
        return VideoLoadRequest(
            imageID: item?.id,
            mediaType: item?.mediaType ?? .image,
            sourcePath: item?.sourcePath,
            sourceAvailable: item.map { library.isSourceAvailable($0) } ?? false
        )
    }

    private var keyboardHelpBinding: Binding<Bool> {
        Binding(
            get: {
                windowNumber > 0 && keyboardHelp.isPresented(for: windowNumber)
            },
            set: { isPresented in
                if !isPresented {
                    keyboardHelp.dismiss()
                }
            }
        )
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
            sourceAvailable: item.map { library.isSourceAvailable($0) },
            freeZoomActive: viewer.freeZoom != nil
        )
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                content(size: proxy.size)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu {
                FinderRevealMenuItem(action: finderRevealAction)
            }
            .background {
                WindowFullScreenObserver(isFullScreen: $isFullScreen)
            }
            .overlay(alignment: .top) {
                if viewer.showsOverlay && !isFullScreen {
                    topBar
                }
            }
            .overlay(alignment: .bottom) {
                if viewer.showsOverlay && !isFullScreen
                    && currentItem?.mediaType != .video
                    && hasMetadataOverlayContent {
                    bottomBar
                }
            }
            .overlay(alignment: .bottom) {
                if currentItem?.mediaType == .video,
                   !isFullScreen || showsFullScreenVideoControls {
                    VideoPlaybackControls(video: video)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                FeedbackOverlay(feedback: library.feedback) {
                    library.dismissFeedback()
                }
                .padding(.bottom, feedbackBottomPadding)
                .animation(.easeInOut(duration: 0.15), value: library.feedback)
            }
            .overlay {
                ViewerZoomEventView(
                    isEnabled: currentItem?.mediaType == .image
                        && !slideshow.isActive,
                    isPanEnabled: viewer.freeZoom != nil
                        && currentItem?.mediaType == .image
                        && !slideshow.isActive,
                    onMagnify: { magnification, anchor in
                        magnify(
                            by: magnification,
                            at: anchor,
                            viewport: proxy.size
                        )
                    },
                    onMagnifyEnded: {
                        finishZoomInteraction()
                    },
                    onCommandScroll: { delta, precise, anchor in
                        commandScroll(
                            delta: delta,
                            precise: precise,
                            at: anchor,
                            viewport: proxy.size
                        )
                    },
                    onPan: { delta, precise in
                        pan(
                            by: delta,
                            precise: precise,
                            viewport: proxy.size
                        )
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay {
                KeyEventView { event in
                    handleKey(event, size: proxy.size)
                }
            }
            .onContinuousHover { phase in
                guard isFullScreen, currentItem?.mediaType == .video else { return }
                if case .active = phase {
                    revealFullScreenVideoControls()
                }
            }
            .onChange(of: proxy.size) { _, newSize in
                clampZoom(to: newSize)
            }
            .task(id: loadRequest(for: proxy.size)) {
                guard currentItem?.mediaType != .video,
                      viewer.freeZoom == nil else {
                    return
                }
                await load(request: loadRequest(for: proxy.size))
            }
            .task(id: videoLoadRequest) {
                await loadVideo(request: videoLoadRequest)
            }
            .task(id: "\(viewer.currentImageID ?? -1)_\(library.metadataRevision)") {
                guard let imageID = viewer.currentImageID else {
                    metadata = nil
                    return
                }
                if metadata?.imageID != imageID {
                    metadata = nil
                }
                let loaded = await library.imageMetadata(for: imageID)
                guard !Task.isCancelled else { return }
                metadata = loaded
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
        .sheet(isPresented: keyboardHelpBinding) {
            KeyboardShortcutSheet()
        }
        .background {
            WindowNumberReader { windowNumber = $0 }
            WindowCloseObserver {
                Task {
                    await ImageCache.shared.removeAll(reason: .viewerClose)
                }
            }
        }
        .onAppear {
            video.resetPreferences()
            video.onPlaybackEnded = { imageID in
                guard slideshow.isActive else { return }
                Task { @MainActor in
                    await slideshow.noteVideoFinished(imageID: imageID)
                }
            }
            if viewer.currentImageID == nil {
                viewer.currentImageID = library.items.first?.id
            }
        }
        .onChange(of: viewer.currentImageID) { _, _ in
            viewTask?.cancel()
            viewTask = nil
            pendingViewImageID = nil
            recordedImageID = nil
            viewer.resetZoom()
            cancelZoomDecode()
        }
        .onChange(of: video.status) { _, status in
            guard case .failed = status,
                  let item = currentItem,
                  item.mediaType == .video,
                  video.imageID == item.imageID,
                  library.isSourceAvailable(item) else {
                return
            }
            if slideshow.isPlaying {
                Task { @MainActor in
                    await slideshow.noteDisplayFailed(imageID: item.imageID)
                }
            }
            Task { @MainActor in
                _ = await library.confirmMissingFromViewer(item: item)
            }
        }
        .onChange(of: slideshow.isActive) { _, active in
            if active {
                viewer.resetZoom()
                cancelZoomDecode()
                if loopBeforeSlideshow == nil {
                    loopBeforeSlideshow = video.isLoopEnabled
                }
                video.isLoopEnabled = false
            } else {
                if let loopBeforeSlideshow {
                    video.isLoopEnabled = loopBeforeSlideshow
                }
                loopBeforeSlideshow = nil
            }
        }
        .onChange(of: slideshow.isPaused) { _, paused in
            guard currentItem?.mediaType == .video else { return }
            if paused {
                video.pause()
            } else if slideshow.isPlaying {
                video.play()
            }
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
                viewer.resetZoom()
                cancelZoomDecode()
                if currentItem?.mediaType == .video {
                    revealFullScreenVideoControls()
                }
            } else {
                fullScreenControlsHideTask?.cancel()
                fullScreenControlsHideTask = nil
                showsFullScreenVideoControls = false
                viewer.resetZoom()
                cancelZoomDecode()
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
            fullScreenControlsHideTask?.cancel()
            fullScreenControlsHideTask = nil
            video.stop()
            viewTask?.cancel()
            viewTask = nil
            pendingViewImageID = nil
            recordedImageID = nil
            viewer.resetZoom()
            cancelZoomDecode()
            finishNavigationMeasurement(item: nil)
            // 実際のウィンドウcloseは WindowCloseObserver が検知して
            // ImageCacheを消去する。再構築でonDisappearが呼ばれても
            // キャッシュを消さないよう、ここでは通知しない。
            slideshow.stop(notify: false)
        }
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        if let item = currentItem, item.mediaType == .video {
            videoContent(item)
        } else if let image {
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
    private func videoContent(_ item: LibraryItem) -> some View {
        let sourceAvailable = library.isSourceAvailable(item)

        ZStack {
            if item.isMissing {
                unavailableMessage("動画の実体がありません", icon: "video.slash")
            } else if !sourceAvailable {
                unavailableMessage("動画のフォルダに接続できません", icon: "wifi.slash")
            } else {
                VideoPlayerView(player: video.player)

                switch video.status {
                case .loading:
                    ProgressView()
                        .controlSize(.large)
                case .failed(let message):
                    unavailableMessage("動画を再生できません", icon: "exclamationmark.triangle")
                        .help(message)
                case .idle, .ready, .playing, .paused, .ended:
                    EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unavailableMessage(_ message: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.largeTitle)
            Text(message)
        }
        .foregroundStyle(.white.opacity(0.8))
        .allowsHitTesting(false)
    }

    private var feedbackBottomPadding: CGFloat {
        if isFullScreen {
            return currentItem?.mediaType == .video ? 76 : 24
        }
        return 72
    }

    private var hasMetadataOverlayContent: Bool {
        guard let metadata, metadata.state == .parsed else { return false }
        if metadata.seed != nil || metadata.model != nil {
            return true
        }
        return metadata.steps != nil && metadata.cfgScale != nil
    }

    @ViewBuilder
    private func imageView(_ image: NSImage, in size: CGSize) -> some View {
        Group {
            if let zoom = viewer.freeZoom, let item = currentItem {
                let displayed = ViewerZoomGeometry.displaySize(
                    scale: zoom.scale,
                    imagePixelSize: imagePixelSize(for: item),
                    displayScale: displayScale
                )
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: displayed.width, height: displayed.height)
                    .offset(x: zoom.offset.width, y: zoom.offset.height)
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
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
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            SpatialTapGesture(count: 2).onEnded { value in
                handleDoubleTap(at: value.location, viewport: size)
            }
        )
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            if let currentIndex {
                Text("\(currentIndex + 1) / \(playbackItemCount)")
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

                HStack(spacing: 8) {
                    Text(fileName(for: item))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.white)
                    Text("\(item.width) × \(item.height)")
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize()
                    if let zoom = viewer.freeZoom {
                        Text("\(zoom.percent)%")
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.7))
                            .fixedSize()
                    }
                }
                .font(.callout)
                .frame(maxWidth: 300, alignment: .leading)
                .help("\(fileName(for: item))\n\(item.width) × \(item.height)")
            }

            if let message = slideshow.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                toggleSlideshow()
            } label: {
                Image(systemName: slideshow.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.white.opacity(0.85))
            .help("スライドショー (Space)")

            Menu {
                ForEach([1.0, 2.0, 3.0, 5.0, 10.0, 15.0, 30.0], id: \.self) { seconds in
                    Button("\(Int(seconds))秒") {
                        slideshow.setIntervalSeconds(seconds)
                    }
                }
            } label: {
                Text("\(Int(slideshow.intervalSeconds))秒")
                    .font(.callout.monospacedDigit())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("スライドショーの間隔")

            Button {
                toggleShuffle(!slideshow.isShuffled)
            } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(
                        slideshow.isShuffled
                            ? Color.accentColor
                            : Color.white.opacity(0.7)
                    )
            }
            .buttonStyle(.borderless)
            .help("シャッフル")

            Menu {
                ForEach(SlideshowEndBehavior.allCases, id: \.self) { behavior in
                    Button {
                        slideshow.setEndBehavior(behavior)
                    } label: {
                        if slideshow.endBehavior == behavior {
                            Label(behavior.label, systemImage: "checkmark")
                        } else {
                            Text(behavior.label)
                        }
                    }
                }
            } label: {
                Image(systemName: slideshow.endBehavior.systemImage)
                    .foregroundStyle(.white.opacity(0.85))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("末尾動作")

            Picker(
                "表示モード",
                selection: Binding(
                    get: { viewer.mode },
                    set: {
                        viewer.setDisplayMode($0)
                        cancelZoomDecode()
                    }
                )
            ) {
                ForEach(ImageDisplayMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .disabled(currentItem?.mediaType == .video)
            .help(currentItem?.mediaType == .video ? "動画は全体フィットで表示します" : "表示モード")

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
            Spacer()

            if let metadata, metadata.state == .parsed {
                if let seed = metadata.seed {
                    Text("Seed \(seed)")
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.7))
                }
                if let model = metadata.model {
                    Text(model)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.white.opacity(0.7))
                }
                if let steps = metadata.steps, let cfg = metadata.cfgScale {
                    Text("Steps \(steps) · CFG \(cfg.formatted(.number.precision(.fractionLength(0...2))))")
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    @MainActor
    private func loadVideo(request: VideoLoadRequest) async {
        guard request.mediaType == .video else {
            video.stop()
            return
        }

        image = nil
        isLoading = false

        guard let item = currentItem,
              item.imageID == request.imageID,
              let url = library.sourceURL(for: item) else {
            video.stop()
            return
        }

        let shouldAutoplay = !(slideshow.isActive && slideshow.isPaused)
        let loaded = await video.load(
            url: url,
            imageID: item.imageID,
            durationMS: item.durationMS,
            autoplay: shouldAutoplay
        )

        guard !Task.isCancelled, viewer.currentImageID == item.imageID else { return }
        guard loaded else { return }

        viewer.displayedImageID = item.imageID
        slideshow.noteDisplayed(imageID: item.imageID)
        scheduleViewRecording(for: item)
        finishNavigationMeasurement(item: item)
    }

    private func revealFullScreenVideoControls() {
        fullScreenControlsHideTask?.cancel()
        showsFullScreenVideoControls = true
        fullScreenControlsHideTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            showsFullScreenVideoControls = false
        }
    }

    @MainActor
    private func load(request: LoadRequest) async {
        guard let item = currentItem else {
            // コレクション切り替え中は前の画像を残し、黒画面を挟まない。
            if slideshow.isTransitioning {
                return
            }
            image = nil
            isLoading = false
            viewer.displayedImageID = nil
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
            viewer.displayedImageID = item.imageID
            slideshow.noteDisplayed(imageID: item.imageID)
        } else {
            image = nil
            viewer.displayedImageID = nil
            await slideshow.noteDisplayFailed(imageID: item.imageID)

            if viewer.currentImageID == item.imageID,
               library.isSourceAvailable(item) {
                // 再読込でこのtaskがキャンセルされても、missing確定と件数更新を
                // 途中で止めないよう、ビューアのtaskから切り離して実行する。
                Task { @MainActor in
                    _ = await library.confirmMissingFromViewer(item: item)
                }
            }
        }
        isLoading = false

        scheduleViewRecording(for: item)
        finishNavigationMeasurement(item: item)

        await prefetch(around: request)
    }

    private func scheduleViewRecording(for item: LibraryItem) {
        guard viewer.displayedImageID == item.imageID,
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
        // 画像送りでこのタスクがキャンセルされたら、新しい先読みは始めない。
        guard !Task.isCancelled,
              request.mode != .actualSize,
              let index = currentIndex else { return }

        let displaySize = CGSize(width: request.width, height: request.height)
        let items = orderedPlaybackItems
        let forwardCount = ViewerPrefetchPlan.forwardCount(
            isPlaying: slideshow.isPlaying,
            configured: AppSettings.prefetchForwardCount
        )

        let forwardRequests = (1...forwardCount).compactMap { offset -> ImageRequest? in
            let targetIndex = index + offset
            guard items.indices.contains(targetIndex) else { return nil }
            return imageRequest(for: items[targetIndex])
        }
        await ImageCache.shared.prefetch(
            forwardRequests,
            displaySize: displaySize,
            scale: request.scale,
            mode: request.mode
        )

        guard !Task.isCancelled else { return }

        let backwardCount = ViewerPrefetchPlan.backwardCount(
            configured: AppSettings.prefetchBackwardCount
        )
        let backwardRequests = (1...backwardCount).compactMap { offset -> ImageRequest? in
            let targetIndex = index - offset
            guard items.indices.contains(targetIndex) else { return nil }
            return imageRequest(for: items[targetIndex])
        }
        guard !Task.isCancelled else { return }
        await ImageCache.shared.prefetch(
            backwardRequests,
            displaySize: displaySize,
            scale: request.scale,
            mode: request.mode
        )
    }

    private func imageRequest(for item: LibraryItem) -> ImageRequest? {
        guard item.mediaType == .image, library.isSourceAvailable(item) else { return nil }
        return ImageRequest(
            identity: item.sha256,
            sourceURL: library.sourceURL(for: item),
            pixelSize: CGSize(width: item.width, height: item.height)
        )
    }

    private func handleKey(_ event: NSEvent, size: CGSize) -> Bool {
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

        if let command = zoomCommand(for: event, modifiers: modifiers),
           currentItem?.mediaType == .image,
           !slideshow.isActive {
            switch command {
            case .zoomIn:
                stepZoom(factor: 1.25, viewport: size)
            case .zoomOut:
                stepZoom(factor: 1 / 1.25, viewport: size)
            case .fit:
                viewer.mode = .fit
                viewer.resetZoom()
                cancelZoomDecode()
            }
            return true
        }

        switch event.keyCode {
        case 49: // Space
            toggleSlideshow()
            return true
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
                // ウィンドウclose時のImageCache消去は WindowCloseObserver が行う。
                slideshow.stop(notify: false)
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

        let isTextInput = event.window?.firstResponder is NSTextView
        if KeyboardShortcutTrigger.shouldPresentHelp(
            characters: event.characters,
            isTextInput: isTextInput
        ) {
            keyboardHelp.present(from: event.window?.windowNumber ?? windowNumber)
            return true
        }

        if !isTextInput,
           viewer.freeZoom != nil,
           ["w", "a", "s", "d"].contains(characters) {
            panByKey(characters, viewport: size)
            return true
        }

        switch characters {
        case "j":
            step(1)
            return true
        case "k":
            step(-1)
            return true
        case "p":
            if currentItem?.mediaType == .video {
                video.togglePlayPause()
            }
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
            guard let item = currentItem else { return false }
            let imageID = item.imageID
            let feedbackDuration: Duration = isFullScreen
                ? .milliseconds(1500)
                : .milliseconds(2500)
            Task { @MainActor in
                let outcome = await library.addToTargetCollection(
                    [imageID],
                    feedbackDuration: feedbackDuration
                )
                if outcome == .noTarget {
                    showsCollectionPicker = true
                }
            }
            return true
        default:
            return false
        }
    }

    private enum ZoomCommand {
        case zoomIn
        case zoomOut
        case fit
    }

    private func zoomCommand(
        for event: NSEvent,
        modifiers: NSEvent.ModifierFlags
    ) -> ZoomCommand? {
        guard modifiers.contains(.command),
              !modifiers.contains(.option),
              !modifiers.contains(.control) else {
            return nil
        }

        switch event.keyCode {
        case 24, 69: // = / +, テンキー +
            return .zoomIn
        case 27, 78: // - / _, テンキー -
            return .zoomOut
        case 29, 82: // 0, テンキー 0
            return .fit
        default:
            break
        }

        let characters = event.characters ?? ""
        let ignoringModifiers = event.charactersIgnoringModifiers ?? ""
        if characters.contains("+")
            || ignoringModifiers.contains("+")
            || ignoringModifiers.contains("=") {
            return .zoomIn
        }
        if characters.contains("-") || ignoringModifiers.contains("-") {
            return .zoomOut
        }
        if characters == "0" || ignoringModifiers == "0" {
            return .fit
        }
        return nil
    }

    private func stepZoom(factor: CGFloat, viewport: CGSize) {
        applyZoom(
            factor: factor,
            anchor: CGPoint(x: viewport.width / 2, y: viewport.height / 2),
            viewport: viewport
        )
    }

    private func magnify(
        by magnification: CGFloat,
        at anchor: CGPoint,
        viewport: CGSize
    ) {
        guard magnification.isFinite else { return }
        applyZoom(
            factor: max(0.01, 1 + magnification),
            anchor: anchor,
            viewport: viewport
        )
    }

    private func commandScroll(
        delta: CGFloat,
        precise: Bool,
        at anchor: CGPoint,
        viewport: CGSize
    ) {
        guard delta.isFinite, delta != 0 else { return }
        let factor = precise
            ? ViewerZoomGeometry.preciseScrollFactor(for: delta)
            : ViewerZoomGeometry.wheelScrollFactor(for: delta)
        applyZoom(factor: factor, anchor: anchor, viewport: viewport)
    }

    private func pan(
        by delta: CGSize,
        precise: Bool,
        viewport: CGSize
    ) {
        guard let item = currentItem,
              item.mediaType == .image,
              !slideshow.isActive,
              let zoom = viewer.freeZoom else {
            return
        }

        // マウスホイールの行デルタはポイントへ換算する。
        let multiplier: CGFloat = precise ? 1 : 32
        let step = CGSize(
            width: delta.width * multiplier,
            height: delta.height * multiplier
        )
        viewer.freeZoom = ViewerZoomGeometry.pan(
            zoom,
            by: step,
            viewport: viewport,
            imagePixelSize: imagePixelSize(for: item),
            displayScale: displayScale
        )
    }

    private func panByKey(_ characters: String, viewport: CGSize) {
        guard let item = currentItem,
              item.mediaType == .image,
              !slideshow.isActive,
              let zoom = viewer.freeZoom else {
            return
        }

        let stepX = viewport.width * 0.25
        let stepY = viewport.height * 0.25
        let delta: CGSize
        switch characters {
        case "w":
            delta = CGSize(width: 0, height: stepY)
        case "s":
            delta = CGSize(width: 0, height: -stepY)
        case "a":
            delta = CGSize(width: stepX, height: 0)
        case "d":
            delta = CGSize(width: -stepX, height: 0)
        default:
            return
        }

        viewer.freeZoom = ViewerZoomGeometry.pan(
            zoom,
            by: delta,
            viewport: viewport,
            imagePixelSize: imagePixelSize(for: item),
            displayScale: displayScale
        )
    }

    private func applyZoom(
        factor: CGFloat,
        anchor: CGPoint,
        viewport: CGSize
    ) {
        guard let item = currentItem,
              item.mediaType == .image,
              !slideshow.isActive,
              factor.isFinite,
              factor > 0,
              let current = currentZoom(viewport: viewport) else {
            return
        }

        let scale = ViewerZoomGeometry.clampedScale(current.scale * factor)
        guard scale != current.scale else { return }

        let zoom = ViewerZoomGeometry.zoomed(
            current,
            to: scale,
            anchor: anchor,
            viewport: viewport,
            imagePixelSize: imagePixelSize(for: item),
            displayScale: displayScale
        )
        viewer.freeZoom = zoom
        scheduleZoomDecode(for: item, immediate: false)
    }

    private func handleDoubleTap(at point: CGPoint, viewport: CGSize) {
        guard let item = currentItem,
              item.mediaType == .image,
              !slideshow.isActive else {
            return
        }

        if viewer.freeZoom != nil || viewer.mode != .fit {
            viewer.mode = .fit
            viewer.resetZoom()
            cancelZoomDecode()
            return
        }

        let start = ViewerZoom(
            scale: ViewerZoomGeometry.clampedScale(
                baseScale(for: item, viewport: viewport)
            ),
            offset: .zero
        )
        viewer.freeZoom = ViewerZoomGeometry.zoomed(
            start,
            to: 1,
            anchor: point,
            viewport: viewport,
            imagePixelSize: imagePixelSize(for: item),
            displayScale: displayScale
        )
        viewer.mode = .actualSize
        scheduleZoomDecode(for: item, immediate: true)
    }

    private func currentZoom(viewport: CGSize) -> ViewerZoom? {
        guard let item = currentItem, item.mediaType == .image else {
            return nil
        }
        if let zoom = viewer.freeZoom {
            return zoom
        }
        return ViewerZoom(
            scale: ViewerZoomGeometry.clampedScale(
                baseScale(for: item, viewport: viewport)
            ),
            offset: .zero
        )
    }

    private func baseScale(for item: LibraryItem, viewport: CGSize) -> CGFloat {
        switch viewer.mode {
        case .fit:
            return ViewerZoomGeometry.fitScale(
                viewport: viewport,
                imagePixelSize: imagePixelSize(for: item),
                displayScale: displayScale
            )
        case .width:
            let pointSize = ViewerZoomGeometry.imagePointSize(
                imagePixelSize: imagePixelSize(for: item),
                displayScale: displayScale
            )
            guard pointSize.width > 0 else { return 1 }
            return viewport.width / pointSize.width
        case .actualSize:
            return 1
        }
    }

    private func imagePixelSize(for item: LibraryItem) -> CGSize {
        CGSize(width: item.width, height: item.height)
    }

    private func clampZoom(to viewport: CGSize) {
        guard let item = currentItem,
              item.mediaType == .image,
              let zoom = viewer.freeZoom else {
            return
        }
        viewer.freeZoom = ViewerZoom(
            scale: zoom.scale,
            offset: ViewerZoomGeometry.clampedOffset(
                zoom.offset,
                scale: zoom.scale,
                viewport: viewport,
                imagePixelSize: imagePixelSize(for: item),
                displayScale: displayScale
            )
        )
    }

    private func finishZoomInteraction() {
        guard let item = currentItem,
              item.mediaType == .image,
              viewer.freeZoom != nil else {
            return
        }
        scheduleZoomDecode(for: item, immediate: true)
    }

    private func scheduleZoomDecode(for item: LibraryItem, immediate: Bool) {
        cancelZoomDecode()
        guard item.mediaType == .image,
              let zoom = viewer.freeZoom,
              let sourceURL = library.sourceURL(for: item) else {
            return
        }

        let request = ImageRequest(
            identity: item.sha256,
            sourceURL: sourceURL,
            pixelSize: imagePixelSize(for: item),
            zoomScale: zoom.scale
        )
        if image == nil {
            isLoading = true
        }
        let scale = displayScale
        let mode = viewer.mode
        let imageID = item.imageID
        let generation = zoomDecodeGeneration

        zoomDecodeTask = Task { @MainActor in
            if !immediate {
                do {
                    try await Task.sleep(for: .milliseconds(150))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }

            let interval = PerformanceLog.signposter.beginInterval("viewer.zoomDecode")
            let decoded = await ImageCache.shared.image(
                for: request,
                displaySize: .zero,
                scale: scale,
                mode: mode
            )
            PerformanceLog.signposter.endInterval("viewer.zoomDecode", interval)

            guard !Task.isCancelled,
                  generation == zoomDecodeGeneration,
                  viewer.currentImageID == imageID,
                  viewer.freeZoom != nil else {
                return
            }
            isLoading = false
            guard let decoded else { return }

            image = NSImage(
                cgImage: decoded.cgImage,
                size: CGSize(
                    width: decoded.pixelSize.width / scale,
                    height: decoded.pixelSize.height / scale
                )
            )
        }
    }

    private func cancelZoomDecode() {
        zoomDecodeTask?.cancel()
        zoomDecodeTask = nil
        zoomDecodeGeneration += 1
    }

    private func step(_ delta: Int) {
        let items = orderedPlaybackItems
        guard let currentImageID = viewer.currentImageID,
              let currentIndex = items.firstIndex(where: { $0.id == currentImageID }) else {
            return
        }

        let next = min(max(currentIndex + delta, 0), items.count - 1)
        guard next != currentIndex else { return }

        slideshow.noteManualAdvance()
        beginNavigationMeasurement()
        viewer.currentImageID = items[next].id
    }

    private func toggleSlideshow() {
        if slideshow.isPlaying {
            slideshow.pause()
        } else if slideshow.isPaused {
            slideshow.resume()
        } else {
            startSlideshow()
        }
    }

    private func startSlideshow(startingAt imageID: Int64? = nil) {
        let imageIDs = library.items.map(\.id)
        guard !imageIDs.isEmpty else { return }

        viewer.resetZoom()
        cancelZoomDecode()
        let startID = imageID ?? viewer.currentImageID ?? imageIDs.first
        slideshow.start(
            imageIDs: imageIDs,
            startingAt: startID,
            canShuffle: library.sortOrder != .random,
            isPlayable: { id in
                guard let item = library.items.first(where: { $0.id == id }) else {
                    return false
                }
                return library.isSourceAvailable(item)
            },
            isDisplayed: { id in
                viewer.displayedImageID == id
            },
            onShow: { id in
                if viewer.currentImageID == id,
                   let item = library.items.first(where: { $0.id == id }),
                   item.mediaType == .video {
                    video.play()
                    viewer.displayedImageID = id
                }
                viewer.currentImageID = id
            },
            onStop: {
                Task {
                    await ImageCache.shared.removeAll(reason: .slideshowStop)
                }
            },
            mediaKind: { id in
                library.items.first(where: { $0.id == id })?.mediaType == .video
                    ? .video
                    : .image
            },
            videoDurationMS: { id in
                library.items.first(where: { $0.id == id })?.durationMS
            },
            onNextCollection: {
                let originalFilter = library.filter
                let candidates = library.collectionIDsAfterCurrent()
                guard !candidates.isEmpty else {
                    return nil
                }

                for nextID in candidates {
                    await library.applyFilter(.collection(nextID))
                    let hasPlayableItem = library.items.contains {
                        library.isSourceAvailable($0)
                    }
                    if hasPlayableItem {
                        return SlideshowSequenceSource(
                            imageIDs: library.items.map(\.id),
                            canShuffle: library.sortOrder != .random
                        )
                    }
                }

                // 行き先がすべて空なら元の一覧へ戻す。
                await library.applyFilter(originalFilter)
                return nil
            }
        )
    }

    private func toggleShuffle(_ value: Bool) {
        let wasActive = slideshow.isActive
        let currentID = viewer.currentImageID
        slideshow.setShuffled(value)

        if wasActive {
            slideshow.stop(notify: false)
            startSlideshow(startingAt: currentID)
        }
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

import SwiftUI

struct ContentView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(ViewerState.self) private var viewer
    @Environment(SlideshowController.self) private var slideshow
    @Environment(KeyboardHelpState.self) private var keyboardHelp
    @Environment(\.openWindow) private var openWindow

    @State private var windowNumber = 0

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 300)
        } content: {
            LibraryGridView { item in
                library.select(item)
                viewer.currentImageID = item.id
                openWindow(id: "viewer")
            }
            .navigationSplitViewColumnWidth(min: 420, ideal: 820)
            .toolbar { toolbar }
        } detail: {
            InspectorView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        }
        .frame(minWidth: 900, minHeight: 560)
        .task {
            await library.start()
        }
        .onChange(of: library.query) { _, _ in
            slideshow.stop()
        }
        .overlay(alignment: .top) {
            banners
        }
        .overlay(alignment: .bottom) {
            FeedbackOverlay(feedback: library.feedback) {
                library.dismissFeedback()
            }
            .padding(.bottom, 16)
            .animation(.easeInOut(duration: 0.15), value: library.feedback)
        }
        .sheet(isPresented: purgeSheetBinding) {
            MissingPurgeSheet()
        }
        .sheet(isPresented: keyboardHelpBinding) {
            KeyboardShortcutSheet()
        }
        .background {
            WindowNumberReader { windowNumber = $0 }
        }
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

    private var purgeSheetBinding: Binding<Bool> {
        Binding(
            get: { library.isPurgeSheetPresented },
            set: { isPresented in
                if !isPresented {
                    library.cancelMissingPurge()
                }
            }
        )
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            SearchField()
            SearchFilterButton()

            Button {
                slideshow.stop()
                library.chooseFolders()
            } label: {
                Label("フォルダを登録", systemImage: "folder.badge.plus")
            }
            .help("フォルダを登録 (⌘O)")

            Button {
                library.rescanAll()
            } label: {
                Label("再スキャン", systemImage: "arrow.clockwise")
            }
            .help("再スキャン (⌘R)")
            .disabled(library.folders.isEmpty || library.isScanning)

            if library.isScanning {
                ProgressView()
                    .controlSize(.small)
                Button("中止") {
                    library.cancelScan()
                }
            }

            SortMenu()

            if library.filter == .missing {
                Button {
                    slideshow.stop()
                    library.beginMissingPurge()
                } label: {
                    Label("実体なしを削除", systemImage: "trash")
                }
                .help("実体なしをライブラリから削除…")
                .disabled(library.purgeState != .idle)
            }

            Slider(
                value: Binding(
                    get: { library.cellWidth },
                    set: { library.setCellWidth($0) }
                ),
                in: AppSettings.minGridCellWidth...AppSettings.maxGridCellWidth
            )
            .frame(width: 100)
            .help("サムネイルの大きさ")

            Text("\(library.items.count) 枚")
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var banners: some View {
        if let openError = library.openError {
            banner(
                title: "ライブラリDBを開けません",
                message: openError,
                showsDismiss: false
            )
        } else if let errorMessage = library.errorMessage {
            banner(
                title: "エラー",
                message: errorMessage,
                showsDismiss: true
            )
        }
    }

    private func banner(title: String, message: String, showsDismiss: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fontWeight(.medium)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            Spacer()

            if showsDismiss {
                Button("閉じる") {
                    library.clearError()
                }
                .controlSize(.small)
            }
        }
        .font(.callout)
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }
}

#Preview {
    ContentView()
        .environment(LibraryStore.preview)
        .environment(ViewerState())
        .environment(SlideshowController())
        .environment(KeyboardHelpState())
}

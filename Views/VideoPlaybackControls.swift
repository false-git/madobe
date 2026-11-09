import SwiftUI

struct VideoPlaybackControls: View {
    @Environment(SlideshowController.self) private var slideshow
    let video: VideoPlaybackController

    @State private var seekingSeconds: Double?

    var body: some View {
        HStack(spacing: 12) {
            Button {
                video.togglePlayPause()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .disabled(!canControl)
            .help(isPlaying ? "一時停止 (P)" : "再生 (P)")

            Text(timeText(displaySeconds))
                .frame(width: 52, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { seekingSeconds ?? video.currentTimeSeconds },
                    set: { seekingSeconds = $0 }
                ),
                in: 0...sliderMaximum,
                onEditingChanged: { editing in
                    if editing {
                        seekingSeconds = video.currentTimeSeconds
                    } else if let seekingSeconds {
                        video.seek(toSeconds: seekingSeconds)
                        self.seekingSeconds = nil
                    }
                }
            )
            .disabled(duration <= 0)

            Text(timeText(duration))
                .frame(width: 52, alignment: .leading)

            Button {
                video.isLoopEnabled.toggle()
            } label: {
                Image(systemName: "repeat")
                    .foregroundStyle(video.isLoopEnabled ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.borderless)
            .disabled(slideshow.isActive)
            .help(slideshow.isActive
                ? "スライドショー中は1回再生します"
                : (video.isLoopEnabled ? "ループをOFF" : "ループをON"))

            Button {
                video.isMuted.toggle()
            } label: {
                Image(systemName: video.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .buttonStyle(.borderless)
            .help(video.isMuted ? "ミュートを解除" : "ミュート")
        }
        .font(.callout.monospacedDigit())
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial)
    }

    private var isPlaying: Bool {
        video.status == .playing
    }

    private var canControl: Bool {
        switch video.status {
        case .ready, .playing, .paused, .ended:
            return true
        case .idle, .loading, .failed:
            return false
        }
    }

    private var duration: Double {
        max(video.durationSeconds ?? 0, 0)
    }

    private var sliderMaximum: Double {
        duration > 0 ? duration : 1
    }

    private var displaySeconds: Double {
        seekingSeconds ?? video.currentTimeSeconds
    }

    private func timeText(_ seconds: Double) -> String {
        VideoDurationFormatter.string(milliseconds: Int64((seconds * 1_000).rounded()))
            ?? "0:00"
    }
}

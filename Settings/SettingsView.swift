import SwiftUI

struct SettingsView: View {
    @AppStorage(AppSettings.slideshowIntervalSecondsKey)
    private var intervalSeconds: Double = SlideshowSettings.defaultIntervalSeconds

    @AppStorage(AppSettings.slideshowEndBehaviorKey)
    private var endBehaviorRaw = SlideshowEndBehavior.loop.rawValue

    @AppStorage(AppSettings.slideshowShuffleKey)
    private var isShuffled = false

    private var intervalBinding: Binding<Double> {
        Binding(
            get: { SlideshowSettings.clampInterval(intervalSeconds) },
            set: { intervalSeconds = SlideshowSettings.clampInterval($0) }
        )
    }

    var body: some View {
        Form {
            Section("スライドショー") {
                Stepper(value: intervalBinding, in: 1...30, step: 1) {
                    Text("間隔: \(Int(intervalBinding.wrappedValue))秒")
                        .monospacedDigit()
                }

                Picker("末尾動作", selection: $endBehaviorRaw) {
                    ForEach(SlideshowEndBehavior.allCases, id: \.rawValue) { behavior in
                        Text(behavior.label).tag(behavior.rawValue)
                    }
                }

                Toggle("シャッフル", isOn: $isShuffled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .padding()
        .onAppear {
            if SlideshowEndBehavior(rawValue: endBehaviorRaw) == nil {
                endBehaviorRaw = SlideshowEndBehavior.loop.rawValue
            }
        }
    }
}

extension SlideshowEndBehavior {
    var label: String {
        switch self {
        case .loop:
            return "ループ"
        case .stop:
            return "停止"
        case .nextCollection:
            return "次のコレクションへ"
        }
    }

    var systemImage: String {
        switch self {
        case .loop:
            return "repeat"
        case .stop:
            return "stop.fill"
        case .nextCollection:
            return "forward.end.fill"
        }
    }
}

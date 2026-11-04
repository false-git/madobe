import Foundation

enum SlideshowEndBehavior: String, CaseIterable, Hashable, Sendable {
    case loop
    case stop
    case nextCollection
}

struct SlideshowConfiguration: Equatable, Sendable {
    var intervalSeconds: Double
    var endBehavior: SlideshowEndBehavior
    var isShuffled: Bool

    static let `default` = SlideshowConfiguration(
        intervalSeconds: 3,
        endBehavior: .loop,
        isShuffled: false
    )
}

enum SlideshowSettings {
    static let defaultIntervalSeconds: Double = 3
    static let minIntervalSeconds: Double = 1
    static let maxIntervalSeconds: Double = 30

    static func clampInterval(_ value: Double) -> Double {
        min(max(value, minIntervalSeconds), maxIntervalSeconds)
    }

    static func load(from defaults: UserDefaults = .standard) -> SlideshowConfiguration {
        let storedInterval = defaults.double(
            forKey: AppSettings.slideshowIntervalSecondsKey
        )
        let interval = storedInterval == 0
            ? defaultIntervalSeconds
            : clampInterval(storedInterval)

        let storedBehavior = defaults.string(
            forKey: AppSettings.slideshowEndBehaviorKey
        )
        let behavior = storedBehavior
            .flatMap(SlideshowEndBehavior.init(rawValue:)) ?? .loop

        return SlideshowConfiguration(
            intervalSeconds: interval,
            endBehavior: behavior,
            isShuffled: defaults.bool(forKey: AppSettings.slideshowShuffleKey)
        )
    }

    static func save(
        _ configuration: SlideshowConfiguration,
        to defaults: UserDefaults = .standard
    ) {
        defaults.set(
            clampInterval(configuration.intervalSeconds),
            forKey: AppSettings.slideshowIntervalSecondsKey
        )
        defaults.set(
            configuration.endBehavior.rawValue,
            forKey: AppSettings.slideshowEndBehaviorKey
        )
        defaults.set(
            configuration.isShuffled,
            forKey: AppSettings.slideshowShuffleKey
        )
    }
}

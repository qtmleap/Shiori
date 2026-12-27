import Foundation
import Observation

/// Global reader & appearance settings persisted to `UserDefaults`.
///
/// Appearance fields are mirrored into their own stored properties so a view that only needs the shelf theme
/// (`shelfAppearance`, `shelfLayout`, `stackSeriesOnShelf`) is not invalidated when a reader-only setting changes.
@Observable
@MainActor
public final class SettingsStore {
    public static let settingsKey = "shiori.readerSettings.v1"
    public static let seededKey = "shiori.didSeedSamples.v1"
    private static let encoder = JSONEncoder()

    /// Full settings value (reader + appearance). Writing it keeps the mirrored appearance properties in sync.
    public var settings: ReaderSettings {
        didSet { syncMirrorsFromSettings() }
    }

    public var shelfAppearance: ShelfAppearance {
        didSet {
            if settings.shelfAppearance != shelfAppearance {
                settings.shelfAppearance = shelfAppearance
            }
        }
    }

    public var shelfLayout: ShelfLayout {
        didSet {
            if settings.shelfLayout != shelfLayout {
                settings.shelfLayout = shelfLayout
            }
        }
    }

    public var stackSeriesOnShelf: Bool {
        didSet {
            if settings.stackSeriesOnShelf != stackSeriesOnShelf {
                settings.stackSeriesOnShelf = stackSeriesOnShelf
            }
        }
    }

    public internal(set) var didSeedSamples: Bool

    /// `nil` = no persistence (tests / previews).
    @ObservationIgnored private let defaults: UserDefaults?

    /// - Parameter defaults: Backing store; pass `nil` for a purely in-memory store (tests).
    public init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        var loaded = ReaderSettings()
        if let data = defaults?.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(ReaderSettings.self, from: data)
        {
            loaded = decoded
        }
        settings = loaded
        shelfAppearance = loaded.shelfAppearance
        shelfLayout = loaded.shelfLayout
        stackSeriesOnShelf = loaded.stackSeriesOnShelf
        didSeedSamples = defaults?.bool(forKey: Self.seededKey) ?? false
    }

    private func syncMirrorsFromSettings() {
        if shelfAppearance != settings.shelfAppearance {
            shelfAppearance = settings.shelfAppearance
        }
        if shelfLayout != settings.shelfLayout {
            shelfLayout = settings.shelfLayout
        }
        if stackSeriesOnShelf != settings.stackSeriesOnShelf {
            stackSeriesOnShelf = settings.stackSeriesOnShelf
        }
    }

    /// Persists `settings` and the sample-seed flag.
    public func save() {
        guard let defaults else { return }
        if let data = try? Self.encoder.encode(settings) {
            defaults.set(data, forKey: Self.settingsKey)
        }
        defaults.set(didSeedSamples, forKey: Self.seededKey)
    }
}

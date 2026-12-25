import QuantumLeapUpdates
import ShioriCore
import SwiftUI

@main
struct ShioriApp: App {
    @UIApplicationDelegateAdaptor(ShioriAppDelegate.self) private var appDelegate
    @State private var jellyfinClient: JellyfinClient
    @State private var downloadManager: DownloadManager
    @State private var libraryStore: LibraryStore
    @State private var lockManager: AppLockManager
    /// Identity-stable, non-observed cover URL helper (see `CoverSourceResolver`).
    @State private var coverSourceResolver: CoverSourceResolver
    @State private var didEnterBackground = false

    @Environment(\.scenePhase) private var scenePhase

    /// Unit tests host their own views; the app then stays empty and touches no persisted data, Keychain or network.
    private static let isHostingUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        // Ensure UIKit-backed Menus, Alerts, TextFields, and TabBars inherit Shiori's vermilion AccentColor instead of system
        // blue
        if let accent = UIColor(named: "AccentColor") {
            UIView.appearance().tintColor = accent
        }
        Self.configureTabBarAppearance()
        let isTestHost = Self.isHostingUnitTests
        let jf = JellyfinClient(restorePersistedSession: !isTestHost)
        let testBooks = FileManager.default.temporaryDirectory.appendingPathComponent("unit-test-host-books")
        let dm = DownloadManager(booksDirectory: isTestHost ? testBooks : nil)
        if !isTestHost { ShioriAppDelegate.downloadManager = dm }
        let ls = LibraryStore(jellyfinClient: jf, downloadManager: dm, inMemoryStore: isTestHost)
        let lm = isTestHost ? Self.inertLockManager() : AppLockManager()
        _jellyfinClient = State(initialValue: jf)
        _downloadManager = State(initialValue: dm)
        _libraryStore = State(initialValue: ls)
        _lockManager = State(initialValue: lm)
        _coverSourceResolver = State(initialValue: CoverSourceResolver(downloadManager: dm, jellyfinClient: jf))
    }

    var body: some Scene {
        WindowGroup {
            if Self.isHostingUnitTests {
                // Still a real window scene for hosted UI tests.
                Color.clear
            } else {
                RootView()
                    .environment(libraryStore)
                    .environment(libraryStore.catalog)
                    .environment(libraryStore.readingState)
                    .environment(libraryStore.settingsStore)
                    .environment(downloadManager)
                    .environment(jellyfinClient)
                    .environment(lockManager)
                    .environment(\.coverSourceResolver, coverSourceResolver)
                    .quantumLeapUpdates(countryCode: Self.storefrontCountryCode)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
                case .background:
                    didEnterBackground = true
                    libraryStore.flushPendingWritesNow()
                    jellyfinClient.flushPendingProgressSync()
                case .active:
                    // Only re-scan local files after a real background round-trip, not on inactive ⇄ active
                    // bounces such as the Face ID prompt (App Lock handling lives in `RootView`).
                    if didEnterBackground {
                        didEnterBackground = false
                        libraryStore.handleAppDidBecomeActive()
                    }
                default:
                    break
            }
        }
    }

    /// Inactive items dark enough for the Maple tab bar (about 7:1). `unselectedItemTintColor` alone does not reach
    /// every item layout.
    private static func configureTabBarAppearance() {
        let inactive = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.68, alpha: 1.0)
                : UIColor(red: 0.34, green: 0.26, blue: 0.18, alpha: 1.0)
        }
        let standard = UITabBarAppearance()
        standard.configureWithDefaultBackground()
        let scrollEdge = UITabBarAppearance()
        scrollEdge.configureWithTransparentBackground()
        for appearance in [standard, scrollEdge] {
            let layouts = [
                appearance.stackedLayoutAppearance,
                appearance.inlineLayoutAppearance,
                appearance.compactInlineLayoutAppearance,
            ]
            for layout in layouts {
                layout.normal.iconColor = inactive
                layout.normal.titleTextAttributes = [.foregroundColor: inactive]
            }
        }
        UITabBar.appearance().standardAppearance = standard
        UITabBar.appearance().scrollEdgeAppearance = scrollEdge
        UITabBar.appearance().unselectedItemTintColor = inactive
    }

    /// App Store the update check asks, from the device region.
    private static var storefrontCountryCode: String {
        Locale.current.region?.identifier.uppercased() ?? "US"
    }

    /// A never-enabled lock manager that leaves `UserDefaults.standard` and the Keychain alone.
    private static func inertLockManager() -> AppLockManager {
        AppLockManager(
            authenticator: LocalAuthenticationEvaluator(),
            defaults: UserDefaults(suiteName: "shiori.unit-test-host") ?? .standard,
            clearLegacyPasscode: {},
        )
    }
}

import QuantumLeapUI
import QuantumLeapUpdates
import ShioriCore
import SwiftUI

/// The app-wide objects, built by `ShioriApp` (or by `UITestingLaunchConfig` for UI tests).
struct ShioriDependencies {
    let jellyfinClient: JellyfinClient
    let downloadManager: DownloadManager
    let libraryStore: LibraryStore
    let lockManager: AppLockManager
    let tipJarOptions: [TipJarOption]
}

@main
struct ShioriApp: App {
    @UIApplicationDelegateAdaptor(ShioriAppDelegate.self) private var appDelegate
    @State private var jellyfinClient: JellyfinClient
    @State private var downloadManager: DownloadManager
    @State private var libraryStore: LibraryStore
    @State private var lockManager: AppLockManager
    @State private var tipJarStore: TipJarStore
    /// Identity-stable, non-observed cover URL helper (see `CoverSourceResolver`).
    @State private var coverSourceResolver: CoverSourceResolver
    @State private var didEnterBackground = false
    /// Finishes tips approved after the purchase sheet closed and has `tipJarStore` thank for them; runs for the
    /// lifetime of the app.
    private let tipTransactionListener: Task<Void, Never>?

    @Environment(\.scenePhase) private var scenePhase

    /// Set when `ShioriUITests` launched the app (`#if DEBUG` only).
    private static let uiTesting = UITestingLaunchConfig.current
    /// Unit tests host their own views; the app then stays empty and touches no persisted data, Keychain or network.
    /// A UI test launch always shows the real screens.
    private static let isHostingUnitTests = uiTesting == nil
        && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        // Ensure UIKit-backed Menus, Alerts, TextFields, and TabBars inherit Shiori's vermilion AccentColor instead of system
        // blue
        if let accent = UIColor(named: "AccentColor") {
            UIView.appearance().tintColor = accent
        }
        let dependencies = Self.makeDependencies()
        let jf = dependencies.jellyfinClient
        let dm = dependencies.downloadManager
        let ls = dependencies.libraryStore
        let tipJar = TipJarStore(options: dependencies.tipJarOptions)
        tipTransactionListener = Self.isHostingUnitTests || Self.uiTesting != nil
            ? nil
            : StoreKitTipJarService.startTransactionListener(for: ShioriTipJar.options) { productID, transactionID in
                await tipJar.recordExternalPurchase(productID: productID, transactionID: transactionID)
            }
        ShioriTabBarAppearance.apply(ls.settingsStore.shelfAppearance)
        _jellyfinClient = State(initialValue: jf)
        _downloadManager = State(initialValue: dm)
        _libraryStore = State(initialValue: ls)
        _lockManager = State(initialValue: dependencies.lockManager)
        _tipJarStore = State(initialValue: tipJar)
        _coverSourceResolver = State(initialValue: CoverSourceResolver(downloadManager: dm, jellyfinClient: jf))
    }

    private static func makeDependencies() -> ShioriDependencies {
        #if DEBUG
        if let uiTesting {
            return uiTesting.makeDependencies()
        }
        #endif
        let isTestHost = isHostingUnitTests
        let jf = JellyfinClient(restorePersistedSession: !isTestHost)
        let testBooks = FileManager.default.temporaryDirectory.appendingPathComponent("unit-test-host-books")
        let dm = DownloadManager(booksDirectory: isTestHost ? testBooks : nil)
        if !isTestHost {
            ShioriAppDelegate.downloadManager = dm
        }
        return ShioriDependencies(
            jellyfinClient: jf,
            downloadManager: dm,
            libraryStore: LibraryStore(jellyfinClient: jf, downloadManager: dm, inMemoryStore: isTestHost),
            lockManager: isTestHost ? inertLockManager() : AppLockManager(),
            tipJarOptions: ShioriTipJar.options,
        )
    }

    var body: some Scene {
        WindowGroup {
            if Self.isHostingUnitTests {
                // Still a real window scene for hosted UI tests.
                Color.clear
            } else {
                rootContent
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

    @ViewBuilder
    private var rootContent: some View {
        #if DEBUG
        if let uiTesting = Self.uiTesting {
            // No auto sync and no update check: UI tests run without the network.
            withAppEnvironment(RootView(autoSyncEnabled: false))
                .defaultAppStorage(UITestingLaunchConfig.defaults)
                .overlay(alignment: .topLeading) { UITestingPersistenceBadge() }
                // Falls back to the scheme `RootView` asks for: a plain `nil` could override it.
                .preferredColorScheme(
                    uiTesting.contains(.darkMode)
                        ? .dark
                        : ShioriPalette(appearance: libraryStore.settingsStore.shelfAppearance).preferredColorScheme,
                )
                .task { await uiTesting.prepare(libraryStore) }
        } else {
            updateCheckingRootView
        }
        #else
        updateCheckingRootView
        #endif
    }

    private var updateCheckingRootView: some View {
        withAppEnvironment(RootView())
            .quantumLeapUpdates(countryCode: Self.storefrontCountryCode)
    }

    private func withAppEnvironment(_ content: some View) -> some View {
        content
            .environment(libraryStore)
            .environment(libraryStore.catalog)
            .environment(libraryStore.readingState)
            .environment(libraryStore.settingsStore)
            .environment(downloadManager)
            .environment(jellyfinClient)
            .environment(lockManager)
            .environment(tipJarStore)
            .environment(\.coverSourceResolver, coverSourceResolver)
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

import QuantumLeapUpdates
import ShioriCore
import SwiftUI

@main
struct ShioriApp: App {
    @State private var jellyfinClient: JellyfinClient
    @State private var downloadManager: DownloadManager
    @State private var libraryStore: LibraryStore
    @State private var lockManager: AppLockManager
    /// Identity-stable, non-observed cover URL helper (see `CoverSourceResolver`).
    @State private var coverSourceResolver: CoverSourceResolver
    @State private var didEnterBackground = false

    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Ensure UIKit-backed Menus, Alerts, TextFields, and TabBars inherit Shiori's vermilion AccentColor instead of system blue
        if let accent = UIColor(named: "AccentColor") {
            UIView.appearance().tintColor = accent
        }
        UITabBar.appearance().unselectedItemTintColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.68, alpha: 1.0)
                : UIColor(red: 0.42, green: 0.36, blue: 0.30, alpha: 1.0)
        }
        let jf = JellyfinClient()
        let dm = DownloadManager()
        let ls = LibraryStore(jellyfinClient: jf, downloadManager: dm)
        let lm = AppLockManager()
        _jellyfinClient = State(initialValue: jf)
        _downloadManager = State(initialValue: dm)
        _libraryStore = State(initialValue: ls)
        _lockManager = State(initialValue: lm)
        _coverSourceResolver = State(initialValue: CoverSourceResolver(downloadManager: dm, jellyfinClient: jf))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(libraryStore)
                .environment(libraryStore.catalog)
                .environment(libraryStore.readingState)
                .environment(libraryStore.settingsStore)
                .environment(downloadManager)
                .environment(jellyfinClient)
                .environment(lockManager)
                .environment(\.coverSourceResolver, coverSourceResolver)
                .quantumLeapUpdates(countryCode: "JP")
                .onOpenURL { url in
                    Task {
                        _ = try? await libraryStore.importLocalEPUB(from: url)
                    }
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
}

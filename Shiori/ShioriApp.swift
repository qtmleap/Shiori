import QuantumLeapUpdates
import ShioriCore
import SwiftUI

@main
struct ShioriApp: App {
    @StateObject private var jellyfinClient: JellyfinClient
    @StateObject private var downloadManager: DownloadManager
    @StateObject private var libraryStore: LibraryStore
    @StateObject private var lockManager: AppLockManager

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
        _jellyfinClient = StateObject(wrappedValue: jf)
        _downloadManager = StateObject(wrappedValue: dm)
        _libraryStore = StateObject(wrappedValue: ls)
        _lockManager = StateObject(wrappedValue: lm)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(jellyfinClient)
                .environmentObject(downloadManager)
                .environmentObject(libraryStore)
                .environmentObject(lockManager)
                .quantumLeapUpdates(countryCode: "JP")
                .onOpenURL { url in
                    _ = try? libraryStore.importLocalEPUB(from: url)
                }
        }
    }
}

import ShioriCore
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var lockManager: AppLockManager
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: Int = 0
    @State private var readerLaunch: ReaderLaunchRequest? = nil
    @State private var isAppInactive: Bool = false

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    var body: some View {
        ZStack {
            TabView(selection: $selectedTab) {
                BookshelfView(onOpenBook: openBook)
                    .tabItem {
                        Label("本棚", systemImage: "books.vertical.fill")
                    }
                    .tag(0)

                DiscoverView(onOpenBook: openBook)
                    .tabItem {
                        Label("見つける", systemImage: "sparkles")
                    }
                    .tag(1)

                BookmarksHistoryView(onOpenBook: openBook)
                    .tabItem {
                        Label("しおり・履歴", systemImage: "bookmark.fill")
                    }
                    .tag(2)

                SettingsView(onOpenBook: openBook)
                    .tabItem {
                        Label("設定", systemImage: "gearshape.fill")
                    }
                    .tag(3)
            }
            .tint(.accentColor)
            .fullScreenCover(item: $readerLaunch) { request in
                ReaderView(book: request.book, initialPage: request.initialPage)
            }

            if isAppInactive && lockManager.isLockEnabled && !lockManager.isLocked {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .overlay(
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 48))
                            .foregroundStyle(Color.accentColor)
                    )
            }

            if lockManager.isLocked {
                PasscodeLockView(mode: .unlock)
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .preferredColorScheme(ShioriPalette(appearance: appearance).preferredColorScheme)
        .tint(.accentColor)
        .onAppear {
            applyGlobalWindowTint()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                isAppInactive = false
            case .inactive:
                isAppInactive = true
            case .background:
                isAppInactive = true
                lockManager.lockIfNeeded()
            @unknown default:
                break
            }
        }
    }

    private func openBook(_ book: MangaItem, page: Int?) {
        readerLaunch = ReaderLaunchRequest(book: book, initialPage: page)
    }

    private func applyGlobalWindowTint() {
        guard let accent = UIColor(named: "AccentColor") else { return }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.tintColor = accent
            }
        }
    }
}

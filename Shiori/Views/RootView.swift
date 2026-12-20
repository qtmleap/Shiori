import ShioriCore
import SwiftUI

struct RootView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(JellyfinClient.self) private var jellyfinClient
    @Environment(AppLockManager.self) private var lockManager
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("shiori.hasCompletedOnboarding") private var hasCompletedOnboarding: Bool = false
    @Namespace private var readerZoomNamespace
    @State private var transitionBox = ReaderTransitionSourceBox()
    @State private var selectedTab: Int = 0
    @State private var readerLaunch: ReaderLaunchRequest?
    @State private var showingFirstLaunchLogin: Bool = false
    @State private var isAppInactive: Bool = false

    /// Mirrored shelf appearance only — reader-setting changes never invalidate the root.
    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    var body: some View {
        ZStack {
            if libraryStore.isLoaded {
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
                .environment(\.readerTransition, ReaderTransitionContext(namespace: readerZoomNamespace, box: transitionBox))
                .fullScreenCover(item: $readerLaunch) { request in
                    ReaderView(book: request.book, initialPage: request.initialPage)
                        .shioriReaderZoomDestination(sourceID: request.sourceID, namespace: readerZoomNamespace)
                }
            } else {
                // Lightweight launch placeholder while the persisted library loads in the background
                // (never treat a not-yet-loaded library as empty).
                WoodShelfBackdrop(appearance: appearance)
            }

            if isAppInactive && lockManager.isLockEnabled && !lockManager.isLocked && !lockManager.isAuthenticating {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .overlay(
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 48))
                            .foregroundStyle(Color.accentColor),
                    )
            }

            if lockManager.isLocked {
                AppLockOverlayView()
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .preferredColorScheme(ShioriPalette(appearance: appearance).preferredColorScheme)
        .tint(.accentColor)
        .fullScreenCover(isPresented: $showingFirstLaunchLogin) {
            ServerConnectionView(
                mode: .onboarding,
                onComplete: {
                    hasCompletedOnboarding = true
                },
                onSkip: {
                    hasCompletedOnboarding = true
                },
            )
        }
        .onAppear {
            applyGlobalWindowTint()
        }
        .task {
            // Decide onboarding only once the persisted library has been loaded.
            await libraryStore.waitUntilLoaded()
            presentFirstLaunchLoginIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
                case .active:
                    isAppInactive = false
                    if lockManager.isLocked {
                        Task { await lockManager.unlock() }
                    }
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
        // Snapshot/group copies may carry stale progress: always hand the reader the live item.
        let sourceID = transitionBox.consumeSourceID() ?? "book-\(book.id)"
        readerLaunch = ReaderLaunchRequest(book: libraryStore.live(book), initialPage: page, sourceID: sourceID)
    }

    private func presentFirstLaunchLoginIfNeeded() {
        if jellyfinClient.isConnected {
            if !hasCompletedOnboarding {
                hasCompletedOnboarding = true
            }
            return
        }
        guard libraryStore.isLoaded, !hasCompletedOnboarding, libraryStore.catalog.isEmpty, !lockManager.isLocked else {
            return
        }
        showingFirstLaunchLogin = true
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

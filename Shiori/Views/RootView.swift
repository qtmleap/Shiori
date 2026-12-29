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
    @State private var opener: BookOpener
    @State private var toastCenter = AppToastCenter()
    @State private var incomingBooks = IncomingBookImporter()
    @State private var showingFirstLaunchLogin: Bool = false
    /// Lock screen / privacy blur, in a window above every presentation (see `AppLockWindowPresenter`).
    @State private var lockWindow = AppLockWindowPresenter()
    /// Foreground = `.active` seen and no `.background` since (transient `.inactive` bounces keep the monitor alive).
    @State private var isInForeground: Bool = false
    @State private var didReportSkippedRecords: Bool = false
    @State private var autoSync = LibraryAutoSyncCoordinator()

    /// `false` keeps the library from syncing on its own (UI tests).
    private let autoSyncEnabled: Bool

    /// - Parameters:
    ///   - initialReaderLaunch: Opens the reader right away (hosted UI tests).
    ///   - autoSyncEnabled: Whether a connected library is kept up to date while the app is in the foreground.
    init(initialReaderLaunch: ReaderLaunchRequest? = nil, autoSyncEnabled: Bool = true) {
        _opener = State(initialValue: BookOpener(readerLaunch: initialReaderLaunch))
        self.autoSyncEnabled = autoSyncEnabled
    }

    /// Identity of one auto-sync period; any change cancels the running monitor and starts a fresh one.
    private struct AutoSyncKey: Hashable {
        let serverURL: String
        let userId: String
        let token: String
    }

    private var autoSyncKey: AutoSyncKey? {
        guard autoSyncEnabled, isInForeground, libraryStore.isLoaded, let session = jellyfinClient.session,
              let token = jellyfinClient.accessToken, !token.isEmpty
        else {
            return nil
        }
        return AutoSyncKey(serverURL: session.serverURL, userId: session.userId, token: token)
    }

    /// Held back while locked: the lock screen would cover the toast until it is gone.
    private var skippedRecordCountToReport: Int {
        lockManager.isLocked ? 0 : libraryStore.skippedLegacyRecordCount
    }

    /// Mirrored shelf appearance only — reader-setting changes never invalidate the root.
    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    var body: some View {
        ZStack {
            if libraryStore.isLoaded, libraryStore.persistenceLoadFailed {
                // An unreadable library must not look like an empty one.
                PersistenceRecoveryView(toasts: toastCenter)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { WoodShelfBackdrop(appearance: appearance) }
            } else if libraryStore.isLoaded {
                TabView(selection: $selectedTab) {
                    BookshelfView(onOpenBook: openBook)
                        .tabItem {
                            Label("本棚", systemImage: "books.vertical.fill")
                                .accessibilityIdentifier("tab.bookshelf")
                        }
                        .tag(0)

                    DiscoverView(onOpenBook: openBook)
                        .tabItem {
                            Label("見つける", systemImage: "sparkles")
                                .accessibilityIdentifier("tab.discover")
                        }
                        .tag(1)

                    BookmarksHistoryView()
                        .tabItem {
                            Label("しおり・履歴", systemImage: "bookmark.fill")
                                .accessibilityIdentifier("tab.bookmarks")
                        }
                        .tag(2)

                    SettingsView(onOpenBook: openBook)
                        .tabItem {
                            Label("設定", systemImage: "gearshape.fill")
                                .accessibilityIdentifier("tab.settings")
                        }
                        .tag(3)
                }
                .background { tabShortcuts }
                // Screens set their own accent tint, so this one mainly reaches the tab bar (also the iPad's top one).
                .tint(ShioriPalette(appearance: appearance).tabSelectionTint)
                .environment(\.readerTransition, ReaderTransitionContext(namespace: readerZoomNamespace, box: transitionBox))
                .environment(\.bookOpener, opener)
                .environment(toastCenter)
                .fullScreenCover(item: $opener.readerLaunch, onDismiss: readerDidDismiss) { request in
                    ReaderView(
                        book: request.book,
                        initialPage: request.initialPage,
                        initialChapterProgress: request.initialChapterProgress,
                        onOpenNextVolume: opener.openAfterReader,
                    )
                    .shioriReaderZoomDestination(sourceID: request.sourceID, namespace: readerZoomNamespace)
                    // Attached outside the `.environment(toastCenter)` above, so the cover does not inherit it.
                    .environment(toastCenter)
                }
            } else {
                // Lightweight launch placeholder while the persisted library loads in the background
                // (never treat a not-yet-loaded library as empty).
                WoodShelfBackdrop(appearance: appearance)
            }

            // Opaque filler only, so content never flashes before the lock window is attached (cold launch).
            // The interactive lock screen lives in `lockWindow`, above sheets and `fullScreenCover`s.
            if lockManager.isLocked {
                WoodShelfBackdrop(appearance: appearance)
                    .ignoresSafeArea()
                    .zIndex(100)
            }
        }
        // Clears the tab bar.
        .appToastOverlay(toastCenter, bottomPadding: 64)
        .background {
            WindowSceneReader { scene in
                lockWindow.attach(
                    to: scene,
                    lockManager: lockManager,
                    settingsStore: settingsStore,
                    onEmergencyReset: libraryStore.performEmergencyLockReset,
                )
            }
        }
        .preferredColorScheme(ShioriPalette(appearance: appearance).preferredColorScheme)
        .tint(.accentColor)
        .fullScreenCover(isPresented: $showingFirstLaunchLogin) {
            ServerConnectionView(
                mode: .onboarding,
                onComplete: {
                    hasCompletedOnboarding = true
                    showingFirstLaunchLogin = false
                },
                onSkip: {
                    hasCompletedOnboarding = true
                },
                onImported: finishOnboardingWithLocalBooks,
            )
            .environment(toastCenter)
        }
        .onOpenURL(perform: importIncomingBook)
        .onChange(of: appearance) { _, newValue in
            ShioriTabBarAppearance.apply(newValue)
        }
        .onChange(of: libraryStore.persistenceWriteError, initial: true) { _, reason in
            if let reason {
                toastCenter.show(PersistenceFeedback.writeFailure(reason), isError: true)
            }
        }
        .onChange(of: skippedRecordCountToReport, initial: true) { _, count in
            guard count > 0, !didReportSkippedRecords else { return }
            didReportSkippedRecords = true
            toastCenter.show(PersistenceFeedback.skippedRecords(count), isError: true)
        }
        .onChange(of: jellyfinClient.isAuthenticationExpired) { _, isExpired in
            if isExpired {
                toastCenter.show(SyncFeedback.authenticationExpiredMessage, isError: true)
            }
        }
        .onAppear {
            opener.attach(library: libraryStore, toasts: toastCenter)
            applyGlobalWindowTint()
            // `onChange` does not fire for the initial phase, so a cold launch straight into `.active` needs this.
            isInForeground = scenePhase == .active
        }
        .task {
            // Decide onboarding only once the persisted library has been loaded.
            await libraryStore.waitUntilLoaded()
            presentFirstLaunchLoginIfNeeded()
        }
        .onChange(of: libraryStore.activeSessionRevision) { _, _ in
            opener.sessionDidChange()
        }
        .onChange(of: libraryStore.persistenceLoadFailed) { _, _ in
            presentFirstLaunchLoginIfNeeded()
        }
        .onChange(of: jellyfinClient.credentialReadError) { _, _ in
            presentFirstLaunchLoginIfNeeded()
        }
        .task(id: autoSyncKey) {
            await runLibraryAutoSync()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
                case .active:
                    lockWindow.isInactive = false
                    isInForeground = true
                    if lockManager.isLocked {
                        Task { await lockManager.unlock() }
                    }
                case .inactive:
                    lockWindow.isInactive = true
                case .background:
                    lockWindow.isInactive = true
                    isInForeground = false
                    lockManager.lockIfNeeded()
                @unknown default:
                    break
            }
            // Synchronously, so the app-switcher snapshot is already covered.
            lockWindow.refresh()
        }
    }

    /// Cmd+1 … Cmd+4 on a hardware keyboard. Invisible buttons, so the shortcuts are also listed while Cmd is held.
    private var tabShortcuts: some View {
        ForEach(RootTabShortcut.allCases, id: \.self) { shortcut in
            Button(shortcut.title) { selectedTab = shortcut.rawValue }
                .keyboardShortcut(shortcut.key, modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // The lock screen is in a window of its own, but the keyboard would still reach this one.
        .disabled(lockManager.isLocked)
    }

    /// Keeps the library fresh while connected and foregrounded (see `LibraryAutoSyncCoordinator`).
    /// Cancelled by `.task(id:)` on background, sign-out, or account/server change.
    private func runLibraryAutoSync() async {
        guard let key = autoSyncKey else { return }
        await autoSync.run(
            sessionID: "\(key.serverURL)|\(key.userId)",
            events: { try jellyfinClient.libraryEvents() },
            isExternalSyncRunning: { libraryStore.catalog.isSyncingJellyfin },
            lastSyncSucceeded: { !libraryStore.catalog.lastSyncFailed },
            sync: {
                // Failures (including a failed page) surface only through `lastSyncFailed`, which the early returns
                // (dropped connection, sync started elsewhere meanwhile) leave untouched — never count those as success.
                guard jellyfinClient.isConnected, !libraryStore.catalog.isSyncingJellyfin else { return false }
                await libraryStore.syncBooksFromJellyfin()
                return !libraryStore.catalog.lastSyncFailed
            },
        )
    }

    private func readerDidDismiss() {
        opener.readerDidClose()
        // Last, so that an unsaved library is not replaced by another message.
        PersistenceFeedback.reportOutstandingFailure(libraryStore.persistenceWriteError, to: toastCenter)
    }

    private func openBook(_ book: MangaItem, page: Int?) {
        opener.open(bookId: book.id, page: page, sourceID: transitionBox.consumeSourceID())
    }

    /// A book sent by another app.
    private func importIncomingBook(_ url: URL) {
        incomingBooks.receive(
            url,
            importBooks: { await libraryStore.importLocalBooks(from: $0) },
            reportUnsupported: { toastCenter.show($0, isError: true) },
            onFinish: { summary in
                libraryStore.reportImport(summary, to: toastCenter)
                if summary.imported.isEmpty {
                    presentFirstLaunchLoginIfNeeded()
                } else {
                    finishOnboardingWithLocalBooks()
                }
            },
        )
    }

    private func finishOnboardingWithLocalBooks() {
        hasCompletedOnboarding = true
        showingFirstLaunchLogin = false
    }

    private func presentFirstLaunchLoginIfNeeded() {
        if jellyfinClient.isConnected {
            if !hasCompletedOnboarding {
                hasCompletedOnboarding = true
            }
            return
        }
        guard libraryStore.isLoaded, !libraryStore.persistenceLoadFailed, libraryStore.catalog.isEmpty,
              jellyfinClient.credentialReadError == nil,
              !hasCompletedOnboarding, !lockManager.isLocked, !incomingBooks.isImporting else { return }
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

/// Tabs that can be selected from a keyboard; the raw value is the tab's tag.
enum RootTabShortcut: Int, CaseIterable {
    case bookshelf, discover, bookmarks, settings

    var title: LocalizedStringKey {
        switch self {
            case .bookshelf: "本棚"
            case .discover: "見つける"
            case .bookmarks: "しおり・履歴"
            case .settings: "設定"
        }
    }

    var key: KeyEquivalent {
        KeyEquivalent(Character(String(rawValue + 1)))
    }
}

import ShioriCore
import SwiftUI
import UIKit

struct ReaderLaunchRequest: Identifiable, Hashable {
    let id = UUID()
    let book: MangaItem
    let initialPage: Int?
    /// Position inside the text chapter at `initialPage`.
    let initialChapterProgress: Double?
    let sourceID: String

    init(book: MangaItem, initialPage: Int?, sourceID: String = "", initialChapterProgress: Double? = nil) {
        self.book = book
        self.initialPage = initialPage
        self.initialChapterProgress = initialChapterProgress
        self.sourceID = sourceID.isEmpty ? "book-\(book.id)" : sourceID
    }
}

struct ReaderView: View {
    let book: MangaItem
    let initialPage: Int?
    var initialChapterProgress: Double?
    /// Closes the reader and opens another book; `nil` never offers the next volume.
    var onOpenNextVolume: ((MangaItem) -> Void)?

    @Environment(LibraryStore.self) var libraryStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.horizontalSizeClass) var sizeClass
    @Environment(\.scenePhase) var scenePhase
    /// The app's toasts, which the full-screen cover hides; repeated here so that a failed save is seen while reading.
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?

    var readingState: ReadingStateStore {
        libraryStore.readingState
    }

    var settingsStore: SettingsStore {
        libraryStore.settingsStore
    }

    var downloadManager: DownloadManager {
        libraryStore.downloadManager
    }

    var isRegularWidth: Bool {
        sizeClass == .regular
    }

    @State var document: EPUBDocument?
    @State var loadError: String?
    @State var widePageIndices: Set<Int> = []
    @State var wideDetectTask: Task<Void, Never>?

    @State var currentPage: Int = 0
    @State var currentSlotIndex: Int = 0
    @State var slots: [SpreadSlot] = []
    /// Bumped only when `slots` content is rebuilt, so the UIKit container invalidates its slot controllers exactly then.
    @State var slotsRevision: Int = 0
    @State var containerSize: CGSize = UIScreen.main.bounds.size
    @State var progressSaveTask: Task<Void, Never>?
    /// Page the book was opened at. Nothing is saved until the reader leaves it (or scrolls / turns inside it).
    @State var openedPage: Int?
    @State var openedMaxVisiblePage: Int?
    @State var hasUserNavigated = false
    @State var hasUnsavedProgressChange = false
    @State var maxVisiblePage = 0
    /// Position inside the current text chapter as shown by the HUD (`1` = chapter end on screen).
    @State var displayedChapterProgress: Double = 0
    @State var displayedTextPage: DisplayedTextPage?
    /// Explicit move for the Webtoon feed; the paged container is driven through `controllerBox`.
    @State var jumpRequest: ReaderJumpRequest?
    @State var lastProgressEventTime: CFTimeInterval = 0

    @State var direction: ReadingDirection = .rtl
    @State var singleCover: Bool = true
    @State var spreadShift: Bool = false

    @State var showHUD: Bool = false
    @State var loupeModeActive: Bool = false
    /// Loupe touch / snapshot state is isolated here: drags only re-evaluate `LoupeOverlayView`.
    @State var loupe = LoupeState()
    @State var controllerBox = ReaderControllerBox()
    /// In-chapter positions of text EPUB chapters (kept across rotation, layout and style changes).
    @State var textProgressStore = TextProgressStore()

    // Slider scrubbing: only the preview card changes while dragging; the page jumps once on release.
    @State var isScrubbing: Bool = false
    @State var scrubPreviewPage: Int = 0
    @State var scrubPreviewThumb: UIImage?
    @State var scrubTask: Task<Void, Never>?

    @State var showingSettingsSheet = false
    @State var showingBookmarkSheet = false
    @State var showingThumbnailsSheet = false
    @State var showingTextSearch = false
    /// Last search, offered again so that one result after the other can be opened.
    @State var textSearchQuery = ""

    @AppStorage(TextLineSpacingPreset.storageKey) private var textLineSpacing: TextLineSpacingPreset = .standard
    @AppStorage(TextMarginPreset.storageKey) private var textMargin: TextMarginPreset = .standard

    var textLayoutOptions: TextLayoutOptions {
        TextLayoutOptions(lineSpacing: textLineSpacing, margin: textMargin)
    }

    var settings: ReaderSettings {
        settingsStore.settings
    }

    var isDoublePageActive: Bool {
        guard settings.layoutMode == .paged else { return false }
        switch settings.spreadMode {
            case .single: return false
            case .double: return true
            case .auto: return containerSize.width > containerSize.height * 1.05
        }
    }

    /// Webtoon mode has no page container to take the loupe's snapshot from.
    var isLoupeAvailable: Bool {
        settings.layoutMode != .webtoon
    }

    var currentSlot: SpreadSlot? {
        slots.indices.contains(currentSlotIndex) ? slots[currentSlotIndex] : nil
    }

    var body: some View {
        let darkBackground = settings.backgroundBrightnessDark
        let activeMark = document == nil ? nil : activeBookmark

        ZStack {
            (darkBackground ? Color.black : Color(uiColor: .systemBackground))
                .ignoresSafeArea()

            // Full-bleed manga canvas outside safe-area GeometryReader so toggling the HUD/status bar never shifts the page
            // frame.
            if let document {
                readerCanvas(document: document)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("reader.canvas")
                    .accessibilityAction(named: Text("次のページ")) { turnPage(by: 1) }
                    .accessibilityAction(named: Text("前のページ")) { turnPage(by: -1) }
                    .accessibilityAction(named: showHUD ? Text("メニューを隠す") : Text("メニューを表示")) {
                        handleTap(action: .toggleHUD)
                    }
                    .ignoresSafeArea()
            }

            // Magnifying loupe (reads `LoupeState` itself; this body never observes the touch point).
            LoupeOverlayView(state: loupe, magnification: settings.loupeMagnification)
                .ignoresSafeArea()

            GeometryReader { geo in
                ZStack {
                    if document == nil {
                        if let loadError {
                            errorView(message: loadError)
                        } else {
                            ProgressView()
                                .tint(darkBackground ? .white : .gray)
                        }
                    }

                    // Hanging Silk Bookmark Ribbon (しおり紐) — always top-right (consistent with Bookshelf & Thumbnails),
                    // positioned cleanly below the top HUD when HUD is visible, or flush at top edge when HUD is hidden.
                    if let mark = activeMark {
                        VStack {
                            HStack {
                                Spacer()
                                Button {
                                    showingBookmarkSheet = true
                                } label: {
                                    ShioriRibbonShape()
                                        .fill(mark.ribbonColor.color)
                                        .frame(width: 20, height: 42)
                                        .shadow(color: .black.opacity(0.42), radius: 4, y: 2)
                                }
                                .accessibilityLabel("しおりを編集")
                                .padding(.trailing, 20)
                            }
                            .padding(.top, showHUD ? (settings.interactionMode == .books ? 68 : 60) : 0)
                            Spacer()
                        }
                        .ignoresSafeArea(edges: showHUD ? [] : .top)
                        .zIndex(20)
                    }

                    // Floating slider scrub preview (page thumbnail + page number + chapter)
                    if isScrubbing, let doc = document {
                        VStack {
                            Spacer()
                            ScrubPreviewCard(
                                thumb: scrubPreviewThumb,
                                page: scrubPreviewPage,
                                pageCount: doc.pageCount,
                                chapter: doc.chapterTitle(forPage: scrubPreviewPage),
                            )
                            .padding(.bottom, 136)
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .allowsHitTesting(false)
                    }

                    // Subtle page indicator when HUD is hidden (mode-specific styling)
                    if !showHUD && settings.showPageNumberOverlay, let doc = document {
                        quietReadingFooter(document: doc)
                            .allowsHitTesting(false)
                    }

                    nextVolumeOverlay

                    // Translucent HUD overlaid cleanly on top of full-bleed page
                    if showHUD {
                        hudOverlay(document: document, bookmark: activeMark)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("reader.hud")
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear {
                    containerSize = geo.size
                }
                .onChange(of: geo.size) { _, newSize in
                    if abs(newSize.width - containerSize.width) > 20 || abs(newSize.height - containerSize.height) > 20 {
                        containerSize = newSize
                        rebuildSlots(preservingPage: currentPage)
                    }
                }
            }
        }
        .overlay {
            // Clears the bottom HUD.
            if let toastCenter {
                AppToastOverlay(center: toastCenter, bottomPadding: showHUD ? 136 : 48)
            }
        }
        // Guarantees white status bar text on dark background & hides status bar reliably inside fullScreenCover
        .preferredColorScheme(darkBackground ? .dark : .light)
        .statusBarHidden(!showHUD)
        .persistentSystemOverlays(showHUD ? .automatic : .hidden)
        .background(StatusBarHidingBridge(hidden: !showHUD))
        .background(ReaderKeyboardBridge(
            isEnabled: !isShowingSheet, focusToken: showHUD, onCommand: handleKeyCommand,
        ))
        .task {
            await loadBook()
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            flushProgressSave()
            libraryStore.flushPendingWritesNow()
            wideDetectTask?.cancel()
            wideDetectTask = nil
            scrubTask?.cancel()
            document?.cancelPrefetch()
            document?.clearImageCaches()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                flushProgressSave()
                libraryStore.flushPendingWritesNow()
            }
        }
        .onChange(of: currentSlotIndex) { _, newIndex in
            guard slots.indices.contains(newIndex) else { return }
            let primary = slots[newIndex].primaryPageIndex
            if currentPage != primary {
                currentPage = primary
            }
            noteVisibleSlotChanged()
        }
        // A rotation can add the final page to the screen without changing the slot index.
        .onChange(of: slotsRevision) { _, _ in
            noteVisibleSlotChanged()
        }
        .onChange(of: currentPage) { _, newPage in
            // During scrubbing `currentPage` never changes, so no decode / prefetch work runs until release.
            document?.prefetchPages(around: newPage, radius: 3)
            noteCurrentPageChanged(to: newPage)
        }
        .onChange(of: settings.layoutMode) { _, _ in
            guard !isLoupeAvailable else { return }
            loupeModeActive = false
            loupe.end()
        }
        .onChange(of: showHUD) { _, _ in
            refreshDisplayedChapterProgress()
        }
        // A known layout is applied without `onTextLayoutReady`, after this update.
        .onChange(of: containerSize) { _, _ in
            Task { refreshDisplayedChapterProgress() }
        }
        .onChange(of: settings.textStyle) { _, _ in
            Task { refreshDisplayedChapterProgress() }
        }
        .onChange(of: textLayoutOptions) { _, _ in
            Task { refreshDisplayedChapterProgress() }
        }
        .sheet(isPresented: Binding(
            get: { showingSettingsSheet && !isRegularWidth },
            set: { showingSettingsSheet = $0 },
        )) {
            readerSettingsContent
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .sheet(isPresented: $showingBookmarkSheet) {
            bookmarkEditor
        }
        .sheet(isPresented: $showingTextSearch) {
            textSearchSheet
        }
        .sheet(isPresented: $showingThumbnailsSheet) {
            if let document {
                PageThumbnailsSheet(
                    book: book,
                    document: document,
                    widePageIndices: widePageIndices,
                    currentPage: currentPage,
                    direction: direction,
                    onSelectPage: { jumpToPage($0) },
                    onSelectBookmark: { jump(to: $0) },
                )
            }
        }
    }
}

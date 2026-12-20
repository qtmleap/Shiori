import ShioriCore
import SwiftUI
import UIKit

struct ReaderLaunchRequest: Identifiable, Hashable {
    let id = UUID()
    let book: MangaItem
    let initialPage: Int?
    let sourceID: String

    init(book: MangaItem, initialPage: Int?, sourceID: String = "") {
        self.book = book
        self.initialPage = initialPage
        self.sourceID = sourceID.isEmpty ? "book-\(book.id)" : sourceID
    }
}

struct ReaderView: View {
    let book: MangaItem
    let initialPage: Int?

    @Environment(LibraryStore.self) var libraryStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.horizontalSizeClass) var sizeClass
    @Environment(\.scenePhase) var scenePhase

    var readingState: ReadingStateStore { libraryStore.readingState }
    var settingsStore: SettingsStore { libraryStore.settingsStore }
    var downloadManager: DownloadManager { libraryStore.downloadManager }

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

    @State var direction: ReadingDirection = .rtl
    @State var singleCover: Bool = true
    @State var spreadShift: Bool = false

    @State var showHUD: Bool = false
    @State var loupeModeActive: Bool = false
    /// Loupe touch / snapshot state is isolated here: drags only re-evaluate `LoupeOverlayView`.
    @State var loupe = LoupeState()
    @State var controllerBox = ReaderControllerBox()

    // Slider scrubbing: only the preview card changes while dragging; the page jumps once on release.
    @State var isScrubbing: Bool = false
    @State var scrubPreviewPage: Int = 0
    @State var scrubPreviewThumb: UIImage?
    @State var scrubTask: Task<Void, Never>?

    @State var showingSettingsSheet = false
    @State var showingBookmarkSheet = false
    @State var showingThumbnailsSheet = false

    var settings: ReaderSettings { settingsStore.settings }

    var isDoublePageActive: Bool {
        guard settings.layoutMode == .paged else { return false }
        switch settings.spreadMode {
            case .single: return false
            case .double: return true
            case .auto: return containerSize.width > containerSize.height * 1.05
        }
    }

    var currentSlot: SpreadSlot? {
        slots.indices.contains(currentSlotIndex) ? slots[currentSlotIndex] : nil
    }

    /// O(1) bookmark lookup for the pages on screen (dictionary lookups, no scan).
    var activeBookmark: ShioriBookmark? {
        if let slot = currentSlot {
            for pageIndex in slot.pageIndices {
                if let mark = readingState.bookmark(forBookId: book.id, pageIndex: pageIndex) {
                    return mark
                }
            }
        }
        return readingState.bookmark(forBookId: book.id, pageIndex: currentPage)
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

                    // Translucent HUD overlaid cleanly on top of full-bleed page
                    if showHUD {
                        hudOverlay(document: document, bookmark: activeMark)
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
        // Guarantees white status bar text on dark background & hides status bar reliably inside fullScreenCover
        .preferredColorScheme(darkBackground ? .dark : .light)
        .statusBarHidden(!showHUD)
        .persistentSystemOverlays(showHUD ? .automatic : .hidden)
        .background(StatusBarHidingBridge(hidden: !showHUD))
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
        }
        .onChange(of: currentPage) { _, newPage in
            scheduleDebouncedProgressSave()
            // During scrubbing `currentPage` never changes, so no decode / prefetch work runs until release.
            document?.prefetchPages(around: newPage, radius: 3)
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
            BookmarkEditorSheet(
                book: book,
                pageIndex: currentPage,
                totalPages: document?.pageCount ?? book.totalPages,
                chapterTitle: document?.chapterTitle(forPage: currentPage),
                existing: activeBookmark,
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingThumbnailsSheet) {
            if let document {
                PageThumbnailsSheet(
                    book: book,
                    document: document,
                    widePageIndices: widePageIndices,
                    currentPage: currentPage,
                    direction: direction,
                ) { targetPage in
                    jumpToPage(targetPage)
                }
            }
        }
    }
}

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

/// Holds the live UIKit page controller without participating in SwiftUI invalidation.
@MainActor
private final class ReaderControllerBox {
    var controller: PageCurlController?
}

struct ReaderView: View {
    let book: MangaItem
    let initialPage: Int?

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    private var readingState: ReadingStateStore { libraryStore.readingState }
    private var settingsStore: SettingsStore { libraryStore.settingsStore }
    private var downloadManager: DownloadManager { libraryStore.downloadManager }

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    @State private var document: EPUBDocument?
    @State private var loadError: String?
    @State private var widePageIndices: Set<Int> = []
    @State private var wideDetectTask: Task<Void, Never>?

    @State private var currentPage: Int = 0
    @State private var currentSlotIndex: Int = 0
    @State private var slots: [SpreadSlot] = []
    /// Bumped only when `slots` content is rebuilt, so the UIKit container invalidates its slot controllers exactly then.
    @State private var slotsRevision: Int = 0
    @State private var containerSize: CGSize = UIScreen.main.bounds.size
    @State private var progressSaveTask: Task<Void, Never>?

    @State private var direction: ReadingDirection = .rtl
    @State private var singleCover: Bool = true
    @State private var spreadShift: Bool = false

    @State private var showHUD: Bool = false
    @State private var loupeModeActive: Bool = false
    /// Loupe touch / snapshot state is isolated here: drags only re-evaluate `LoupeOverlayView`.
    @State private var loupe = LoupeState()
    @State private var controllerBox = ReaderControllerBox()

    // Slider scrubbing: only the preview card changes while dragging; the page jumps once on release.
    @State private var isScrubbing: Bool = false
    @State private var scrubPreviewPage: Int = 0
    @State private var scrubPreviewThumb: UIImage? = nil
    @State private var scrubTask: Task<Void, Never>?

    @State private var showingSettingsSheet = false
    @State private var showingBookmarkSheet = false
    @State private var showingThumbnailsSheet = false

    private var settings: ReaderSettings { settingsStore.settings }

    private var isDoublePageActive: Bool {
        guard settings.layoutMode == .paged else { return false }
        switch settings.spreadMode {
        case .single: return false
        case .double: return true
        case .auto: return containerSize.width > containerSize.height * 1.05
        }
    }

    private var currentSlot: SpreadSlot? {
        slots.indices.contains(currentSlotIndex) ? slots[currentSlotIndex] : nil
    }

    /// O(1) bookmark lookup for the pages on screen (dictionary lookups, no scan).
    private var activeBookmark: ShioriBookmark? {
        if let slot = currentSlot {
            for p in slot.pageIndices {
                if let mark = readingState.bookmark(forBookId: book.id, pageIndex: p) {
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

            // Full-bleed manga canvas outside safe-area GeometryReader so toggling the HUD/status bar never shifts the page frame.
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
                                chapter: doc.chapterTitle(forPage: scrubPreviewPage)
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
            set: { showingSettingsSheet = $0 }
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
                existing: activeBookmark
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
                    direction: direction
                ) { targetPage in
                    jumpToPage(targetPage)
                }
            }
        }
    }

    // MARK: - Reader Canvas

    @ViewBuilder
    private func readerCanvas(document: EPUBDocument) -> some View {
        let s = settings
        ZStack {
            if s.layoutMode == .webtoon {
                WebtoonReaderView(
                    document: document,
                    currentPage: $currentPage,
                    marginCropEnabled: s.marginCropEnabled,
                    colorAdjustment: s.colorAdjustment,
                    darkBackground: s.backgroundBrightnessDark,
                    onToggleHUD: {
                        guard !showingSettingsSheet else { return }
                        withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                    },
                    onUserScroll: {
                        hideHUDIfVisible()
                    }
                )
            } else {
                // Pure UIKit page container for curl / slide / fade: bitmaps are drawn straight by image views
                // (crop = layer rect, colour = GPU overlay), so there is no per-turn CPU compositing.
                PageCurlContainer(
                    document: document,
                    slots: slots,
                    slotsRevision: slotsRevision,
                    currentSlotIndex: $currentSlotIndex,
                    direction: direction,
                    transitionStyle: s.transitionStyle,
                    darkBackground: s.backgroundBrightnessDark,
                    hidesSystemBars: !showHUD,
                    canSwipeDownToDismiss: !loupeModeActive && !showingSettingsSheet && !isScrubbing,
                    marginCropEnabled: s.marginCropEnabled,
                    colorAdjustment: s.colorAdjustment,
                    tapZonesEnabled: s.tapZonesEnabled,
                    interactionMode: s.interactionMode,
                    onTapAction: { action in handleTap(action: action) },
                    onLongPressChanged: { point, size, image in
                        loupe.update(point: point, size: size, image: image)
                    },
                    onLongPressEnded: {
                        loupe.end()
                    },
                    onSlotChanged: { _ in
                        hideHUDIfVisible()
                    },
                    onSwipeDownDismiss: {
                        flushProgressSave()
                        dismiss()
                    },
                    onControllerReady: { controller in
                        controllerBox.controller = controller
                    }
                )
                // Recreate UIPageViewController only when transition style or single/double-page mode changes
                // (prevents UIKit .pageCurl from retaining a stale 2-page spread across iPad rotation).
                .id("pvc-\(s.transitionStyle.rawValue)-\(isDoublePageActive)")
                .ignoresSafeArea()
            }

            if loupeModeActive {
                GeometryReader { canvas in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let snapshot = loupe.snapshotImage ?? controllerBox.controller?.snapshotCurrentSlot()
                                    loupe.update(point: value.location, size: canvas.size, image: snapshot)
                                }
                                .onEnded { _ in
                                    loupe.end()
                                }
                        )
                }
            }
        }
    }

    @ViewBuilder
    private func quietReadingFooter(document doc: EPUBDocument) -> some View {
        let darkBackground = settings.backgroundBrightnessDark
        let label = currentSlot?.label(totalPages: doc.pageCount) ?? "\(currentPage + 1) / \(doc.pageCount)"
        let percent = doc.pageCount > 0 ? Int((Double(currentPage + 1) / Double(doc.pageCount) * 100).rounded()) : 0
        let fg: Color = darkBackground ? .white.opacity(0.65) : .secondary

        switch settings.interactionMode {
        case .kindle:
            // Kindle-style minimal bottom footer: page left, percent right, hairline progress bar
            VStack(spacing: 4) {
                Spacer()
                HStack {
                    Text("P.\(label)")
                    Spacer()
                    Text("\(percent)%")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(fg)
                .padding(.horizontal, 18)

                GeometryReader { barGeo in
                    let ratio = doc.pageCount > 1 ? CGFloat(currentPage + 1) / CGFloat(doc.pageCount) : 1
                    ZStack(alignment: direction == .rtl ? .trailing : .leading) {
                        Capsule()
                            .fill(fg.opacity(0.22))
                        Capsule()
                            .fill(fg.opacity(0.72))
                            .frame(width: max(4, barGeo.size.width * ratio))
                    }
                }
                .frame(height: 2)
                .padding(.horizontal, 18)
                .padding(.bottom, 6)
            }
        case .books:
            // Apple Books-style centered subtle page number with translucent pill backing so it stays readable over full-bleed manga pages
            VStack {
                Spacer()
                Text(label)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(darkBackground ? Color.white.opacity(0.88) : Color.primary.opacity(0.78))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(
                        darkBackground
                            ? Color.black.opacity(0.55)
                            : Color(uiColor: .systemBackground).opacity(0.82),
                        in: Capsule()
                    )
                    .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity)
        case .iBunkoS:
            // Classic iBunkoS compact corner pill
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Text(label)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(.trailing, 14)
                        .padding(.bottom, 10)
                }
            }
        }
    }

    // MARK: - HUD Overlay (44x44pt hit targets; mode-matched visual style for Books / Kindle / iBunkoS)

    private func hudOverlay(document: EPUBDocument?, bookmark: ShioriBookmark?) -> some View {
        let s = settings
        let displayedPage = isScrubbing ? scrubPreviewPage : currentPage
        let pageCount = document?.pageCount ?? 0
        let liveSlotLabel: String = {
            if isScrubbing, pageCount > 0 {
                return "\(scrubPreviewPage + 1) / \(pageCount)"
            }
            return currentSlot?.label(totalPages: pageCount) ?? "\(currentPage + 1) / \(max(pageCount, 1))"
        }()

        return VStack(spacing: 0) {
            ReaderTopBar(
                title: book.displayTitle,
                chapter: document?.chapterTitle(forPage: currentPage),
                slotLabel: pageCount > 0 ? liveSlotLabel : nil,
                interactionMode: s.interactionMode,
                isRegularWidth: isRegularWidth,
                darkBackground: s.backgroundBrightnessDark,
                isDoublePageActive: isDoublePageActive,
                spreadShift: spreadShift,
                loupeModeActive: loupeModeActive,
                bookmarkColor: bookmark?.ribbonColor.color,
                hasBookmark: bookmark != nil,
                showingSettings: $showingSettingsSheet,
                onBack: {
                    flushProgressSave()
                    dismiss()
                },
                onShowThumbnails: {
                    showingThumbnailsSheet = true
                },
                onToggleSpreadShift: {
                    spreadShift.toggle()
                    libraryStore.updatePerBookReaderOptions(
                        bookId: book.id,
                        direction: direction,
                        singleCover: singleCover,
                        spreadShift: spreadShift
                    )
                    rebuildSlots(preservingPage: currentPage)
                },
                onToggleLoupe: {
                    loupeModeActive.toggle()
                    if !loupeModeActive { loupe.end() }
                },
                onBookmark: {
                    flushProgressSave()
                    showingBookmarkSheet = true
                },
                popoverContent: { readerSettingsContent.frame(width: 390, height: 510) }
            )

            if loupeModeActive {
                HStack(spacing: 8) {
                    Image(systemName: "plus.magnifyingglass")
                        .foregroundStyle(Color.accentColor)
                    Text("ルーペ")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("終了") {
                        loupeModeActive = false
                        loupe.end()
                    }
                    .font(.caption.weight(.bold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(.regularMaterial)
            }

            Spacer()

            if let doc = document {
                if s.interactionMode == .books {
                    BooksThumbnailScrubberPill(
                        document: doc,
                        direction: direction,
                        displayedPage: displayedPage,
                        slotLabel: pageCount > 0 ? liveSlotLabel : nil,
                        isRegularWidth: isRegularWidth,
                        darkBackground: s.backgroundBrightnessDark,
                        bookId: book.id,
                        onScrubChanged: { target in scrubChanged(to: target, in: doc) },
                        onScrubEditing: { editing in scrubEditing(editing, in: doc) }
                    )
                } else {
                    ReaderBottomBar(
                        pageCount: doc.pageCount,
                        direction: direction,
                        // The slider shows the scrub target while dragging, the real page otherwise (no mirrored @State).
                        displayedPage: displayedPage,
                        slotLabel: liveSlotLabel,
                        currentPage: currentPage,
                        interactionMode: s.interactionMode,
                        isRegularWidth: isRegularWidth,
                        darkBackground: s.backgroundBrightnessDark,
                        loupeModeActive: loupeModeActive,
                        bookId: book.id,
                        onScrubChanged: { target in scrubChanged(to: target, in: doc) },
                        onScrubEditing: { editing in scrubEditing(editing, in: doc) },
                        onShowThumbnails: { showingThumbnailsSheet = true },
                        onToggleLoupe: {
                            loupeModeActive.toggle()
                            if !loupeModeActive { loupe.end() }
                        }
                    )
                }
            }
        }
        .foregroundStyle(.primary)
    }

    private var readerSettingsContent: some View {
        ReaderSettingsSheet(
            bookId: book.id,
            initialSettings: settingsStore.settings,
            initialDirection: direction,
            initialSingleCover: singleCover,
            initialSpreadShift: spreadShift,
            onLiveColorAdjustmentChanged: { adjustment in
                controllerBox.controller?.applyColorAdjustment(adjustment)
            },
            onCommitted: { commit in applySettingsCommit(commit) }
        )
    }

    private func errorView(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.yellow)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Button("本棚へ戻る") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Actions & Lifecycle

    private func loadBook() async {
        // Resume from the *live* state: `book` is a snapshot taken when the reader was launched.
        let liveBook = libraryStore.live(book)
        let state = readingState.state(for: liveBook)

        guard let url = downloadManager.localURL(for: liveBook),
              FileManager.default.fileExists(atPath: url.path) else {
            loadError = String(localized: "未ダウンロード")
            return
        }

        let result: Result<EPUBDocument, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try EPUBParser.openCached(url: url))
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let doc):
            let global = settingsStore.settings
            self.document = doc
            self.widePageIndices = doc.knownWidePageIndices()
            self.direction = state.preferredDirection ?? doc.metadata.pageProgressionDirection ?? global.readingDirection
            self.singleCover = state.singleCoverOverride ?? global.singleCoverPage
            self.spreadShift = state.spreadShiftOverride ?? global.spreadShift

            let startPage = min(max(initialPage ?? state.currentPage, 0), max(0, doc.pageCount - 1))
            self.currentPage = startPage
            self.scrubPreviewPage = startPage
            rebuildSlots(preservingPage: startPage, force: true)
            doc.prefetchPages(around: startPage, radius: 3)
            saveCurrentProgress()
            startWidePageDetection(for: doc)
        case .failure(let error):
            self.loadError = error.localizedDescription
        }
    }

    /// Header-only (no bitmap decode) spread detection; wide pages found in a batch re-flow the slots.
    private func startWidePageDetection(for doc: EPUBDocument) {
        wideDetectTask?.cancel()
        wideDetectTask = Task {
            _ = await doc.detectWidePageIndicesHeaderOnly { batch in
                Task { @MainActor in
                    mergeWidePages(batch)
                }
            }
        }
    }

    private func mergeWidePages(_ found: Set<Int>) {
        guard !found.isEmpty, !found.isSubset(of: widePageIndices) else { return }
        widePageIndices.formUnion(found)
        // Wide pages only influence the layout in double-page mode.
        if isDoublePageActive {
            rebuildSlots(preservingPage: currentPage)
        }
    }

    /// Rebuilds `slots`. `slotsRevision` is bumped only when the slot list really changed (or `force`).
    private func rebuildSlots(preservingPage pageIndex: Int, force: Bool = false) {
        guard let document else { return }
        let newSlots = SpreadLayoutEngine.buildSlots(
            pageCount: document.pageCount,
            isDoublePage: isDoublePageActive,
            singleCoverPage: singleCover,
            spreadShift: spreadShift,
            widePageIndices: widePageIndices
        )
        let newIndex = SpreadLayoutEngine.slotIndex(containing: pageIndex, in: newSlots)
        if force || newSlots != slots {
            slots = newSlots
            slotsRevision &+= 1
        }
        if currentSlotIndex != newIndex {
            currentSlotIndex = newIndex
        }
    }

    private func jumpToPage(_ pageIndex: Int) {
        guard let document else { return }
        let clamped = min(max(pageIndex, 0), max(0, document.pageCount - 1))
        currentPage = clamped
        if settings.layoutMode == .paged {
            currentSlotIndex = SpreadLayoutEngine.slotIndex(containing: clamped, in: slots)
        }
    }

    // MARK: Scrubbing

    private func scrubEditing(_ editing: Bool, in doc: EPUBDocument) {
        withAnimation(.easeInOut(duration: 0.15)) {
            isScrubbing = editing
        }
        if editing {
            scrubPreviewPage = currentPage
            updateScrubPreview(page: currentPage, in: doc)
        } else {
            scrubTask?.cancel()
            scrubPreviewThumb = nil
            // Single jump on release: decode + prefetch happen once, for the final page only.
            if scrubPreviewPage != currentPage {
                jumpToPage(scrubPreviewPage)
            }
        }
    }

    private func scrubChanged(to target: Int, in doc: EPUBDocument) {
        guard isScrubbing else {
            // Non-drag adjustments (e.g. VoiceOver increment) apply immediately.
            jumpToPage(target)
            return
        }
        guard target != scrubPreviewPage else { return }
        scrubPreviewPage = target
        updateScrubPreview(page: target, in: doc)
    }

    private func updateScrubPreview(page: Int, in doc: EPUBDocument) {
        scrubTask?.cancel()
        scrubTask = Task { @MainActor in
            let thumb = await doc.loadThumbnail(at: page, maxDimension: 180)
            guard !Task.isCancelled, isScrubbing, scrubPreviewPage == page else { return }
            scrubPreviewThumb = thumb
        }
    }

    // MARK: Settings

    private func toggleMarginCrop() {
        var updated = settingsStore.settings
        updated.marginCropEnabled.toggle()
        settingsStore.settings = updated
        libraryStore.saveSettings()
        controllerBox.controller?.applyMarginCrop(updated.marginCropEnabled)
    }

    private func applySettingsCommit(_ commit: ReaderSettingsCommit) {
        let directionChanged = direction != commit.direction
        let coverChanged = singleCover != commit.singleCover
        let shiftChanged = spreadShift != commit.spreadShift
        direction = commit.direction
        singleCover = commit.singleCover
        spreadShift = commit.spreadShift

        UIApplication.shared.isIdleTimerDisabled = commit.settings.keepScreenAwake

        // Only layout-affecting changes re-flow the slots; colour / crop / theme changes are applied in place by UIKit.
        let layoutChanged = directionChanged || coverChanged || shiftChanged
            || commit.previousSettings.spreadMode != commit.settings.spreadMode
            || commit.previousSettings.layoutMode != commit.settings.layoutMode
        if layoutChanged {
            rebuildSlots(preservingPage: currentPage)
        }
    }

    // MARK: Taps & progress

    private func hideHUDIfVisible() {
        guard showHUD, !showingSettingsSheet, !isScrubbing else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            showHUD = false
        }
    }

    private func handleTap(action: ReaderTapAction) {
        // Prevent accidental background page turn while Settings live-preview sheet is open
        guard !showingSettingsSheet else { return }
        switch action {
        case .toggleHUD:
            withAnimation(.easeInOut(duration: 0.2)) {
                showHUD.toggle()
            }
        case .nextPage:
            if showHUD && settings.interactionMode == .kindle {
                // In Kindle mode the top HUD strip covers the toggle zone, so tapping the page while HUD is up dismisses it cleanly.
                hideHUDIfVisible()
            } else {
                hideHUDIfVisible()
                stepSlot(by: +1)
            }
        case .previousPage:
            if showHUD && settings.interactionMode == .kindle {
                hideHUDIfVisible()
            } else {
                hideHUDIfVisible()
                stepSlot(by: -1)
            }
        }
    }

    private func stepSlot(by delta: Int) {
        let next = currentSlotIndex + delta
        guard slots.indices.contains(next) else { return }
        currentSlotIndex = next
    }

    private func scheduleDebouncedProgressSave() {
        progressSaveTask?.cancel()
        progressSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            saveCurrentProgress()
        }
    }

    private func flushProgressSave() {
        progressSaveTask?.cancel()
        progressSaveTask = nil
        saveCurrentProgress()
    }

    private func saveCurrentProgress() {
        guard let document else { return }
        libraryStore.updateReadingProgress(
            bookId: book.id,
            currentPage: currentPage,
            totalPages: document.pageCount
        )
    }
}

// MARK: - HUD Sub-views

private struct HUDIconButton: View {
    let systemName: String
    var isActive: Bool = false
    var tint: Color? = nil
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.subheadline.weight(.semibold))
                .frame(width: 36, height: 36)
                .background(isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
                .foregroundStyle(isActive ? .white : (tint ?? .primary))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

private struct ReaderTopBar<PopoverContent: View>: View {
    let title: String
    let chapter: String?
    let slotLabel: String?
    let interactionMode: ReaderInteractionMode
    let isRegularWidth: Bool
    let darkBackground: Bool
    let isDoublePageActive: Bool
    let spreadShift: Bool
    let loupeModeActive: Bool
    let bookmarkColor: Color?
    let hasBookmark: Bool
    @Binding var showingSettings: Bool
    let onBack: () -> Void
    let onShowThumbnails: () -> Void
    let onToggleSpreadShift: () -> Void
    let onToggleLoupe: () -> Void
    let onBookmark: () -> Void
    @ViewBuilder let popoverContent: () -> PopoverContent

    var body: some View {
        switch interactionMode {
        case .books:
            booksFloatingTopBar
        case .kindle:
            kindleTopBar
        case .iBunkoS:
            iBunkoTopBar
        }
    }

    // MARK: Apple Books style — floating Liquid Glass capsule clusters + trailing page badge

    private var booksFloatingTopBar: some View {
        VStack(alignment: .trailing, spacing: 10) {
            HStack(spacing: 12) {
                // Left floating capsule: Back + Pages/TOC
                HStack(spacing: 2) {
                    glassCapsuleIcon(systemName: "chevron.left", label: "戻る", action: onBack)
                    glassCapsuleIcon(systemName: "list.bullet", label: "ページ一覧", action: onShowThumbnails)
                }
                .padding(.horizontal, 4)
                .shioriGlassCapsule(darkBackground: darkBackground)

                Spacer(minLength: 8)

                // Right floating capsule: [Spread Offset] + AA (Settings) + Magnifying Glass (Loupe) + Bookmark
                HStack(spacing: 2) {
                    if isDoublePageActive {
                        glassCapsuleIcon(
                            systemName: "rectangle.2.swap",
                            isActive: spreadShift,
                            label: "見開きズレ補正",
                            action: onToggleSpreadShift
                        )
                        .help("見開きズレ補正")
                    }

                    glassCapsuleIcon(systemName: "textformat.size", label: "リーダー設定") {
                        showingSettings = true
                    }
                    .popover(isPresented: Binding(
                        get: { showingSettings && isRegularWidth },
                        set: { showingSettings = $0 }
                    ), arrowEdge: .top) {
                        popoverContent()
                    }

                    glassCapsuleIcon(
                        systemName: "magnifyingglass",
                        isActive: loupeModeActive,
                        label: "ルーペ",
                        action: onToggleLoupe
                    )

                    glassCapsuleIcon(
                        systemName: hasBookmark ? "bookmark.fill" : "bookmark",
                        tint: bookmarkColor,
                        label: "しおり",
                        action: onBookmark
                    )
                }
                .padding(.horizontal, 4)
                .shioriGlassCapsule(darkBackground: darkBackground)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .background(alignment: .top) {
            LinearGradient(
                colors: [
                    (darkBackground ? Color.black : Color(uiColor: .systemBackground)).opacity(0.42),
                    .clear
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }

    private func glassCapsuleIcon(
        systemName: String,
        isActive: Bool = false,
        tint: Color? = nil,
        label: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : (tint ?? .primary))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    // MARK: Kindle style — minimal translucent bar with Aa & Bookmark

    private var kindleTopBar: some View {
        HStack(spacing: 4) {
            HUDIconButton(systemName: "chevron.left", label: "戻る", action: onBack)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let chapter {
                    Text(chapter)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isDoublePageActive {
                HUDIconButton(
                    systemName: "rectangle.2.swap",
                    isActive: spreadShift,
                    label: "見開きズレ補正",
                    action: onToggleSpreadShift
                )
                .help("見開きズレ補正")
            }

            HUDIconButton(systemName: "textformat.size", label: "リーダー設定") {
                showingSettings = true
            }
            .popover(isPresented: Binding(
                get: { showingSettings && isRegularWidth },
                set: { showingSettings = $0 }
            ), arrowEdge: .top) {
                popoverContent()
            }

            HUDIconButton(
                systemName: hasBookmark ? "bookmark.fill" : "bookmark",
                tint: bookmarkColor,
                label: "しおり",
                action: onBookmark
            )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            barBackground
        }
    }

    // MARK: iBunkoS style — classic full-featured Japanese reader top bar

    private var iBunkoTopBar: some View {
        HStack(spacing: 4) {
            HUDIconButton(systemName: "chevron.left", label: "戻る", action: onBack)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let chapter {
                    Text(chapter)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isDoublePageActive {
                HUDIconButton(
                    systemName: "rectangle.2.swap",
                    isActive: spreadShift,
                    label: "見開きズレ補正",
                    action: onToggleSpreadShift
                )
                .help("見開きズレ補正")
            }

            HUDIconButton(
                systemName: "plus.magnifyingglass",
                isActive: loupeModeActive,
                label: "ルーペ",
                action: onToggleLoupe
            )

            HUDIconButton(
                systemName: hasBookmark ? "bookmark.fill" : "bookmark",
                tint: bookmarkColor,
                label: "しおり",
                action: onBookmark
            )

            HUDIconButton(systemName: "slider.horizontal.3", label: "リーダー設定") {
                showingSettings = true
            }
            .popover(isPresented: Binding(
                get: { showingSettings && isRegularWidth },
                set: { showingSettings = $0 }
            ), arrowEdge: .top) {
                popoverContent()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            barBackground
        }
    }

    @ViewBuilder
    private var barBackground: some View {
        if isRegularWidth {
            (darkBackground ? Color(white: 0.10).opacity(0.95) : Color(uiColor: .systemBackground).opacity(0.96))
                .ignoresSafeArea(edges: .top)
        } else {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea(edges: .top)
        }
    }
}

// MARK: - Apple Books Floating Thumbnail Filmstrip Scrubber Pill

private struct BooksThumbnailScrubberPill: View {
    let document: EPUBDocument
    let direction: ReadingDirection
    let displayedPage: Int
    let slotLabel: String?
    let isRegularWidth: Bool
    let darkBackground: Bool
    let bookId: String
    let onScrubChanged: (Int) -> Void
    let onScrubEditing: (Bool) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @State private var isDragging = false

    private var pageCount: Int { max(document.pageCount, 1) }

    private var sampleCount: Int {
        min(pageCount, isRegularWidth ? 14 : 9)
    }

    /// Evenly-spaced sample page indices in visual left-to-right order (RTL places page 0 on the right).
    private var samplePages: [Int] {
        let count = sampleCount
        guard count > 1 else { return [0] }
        let ascending = (0..<count).map { slot in
            Int((Double(slot) / Double(count - 1) * Double(pageCount - 1)).rounded())
        }
        return direction == .rtl ? ascending.reversed() : ascending
    }

    var body: some View {
        VStack(spacing: 8) {
            if let slotLabel {
                Text(slotLabel)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(darkBackground ? Color.white.opacity(0.92) : Color.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        darkBackground
                            ? AnyShapeStyle(Color.black.opacity(0.68))
                            : AnyShapeStyle(.regularMaterial),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                darkBackground ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                                lineWidth: 0.5
                            )
                    )
            }

            GeometryReader { geo in
            let stripWidth = max(geo.size.width, 1)
            let ratio = pageCount > 1 ? CGFloat(displayedPage) / CGFloat(pageCount - 1) : 0
            let visualRatio = direction == .rtl ? (1.0 - ratio) : ratio
            let lensWidth = max(22, min(36, stripWidth / CGFloat(max(sampleCount, 1))))
            let usableTravel = max(0, stripWidth - lensWidth)
            let lensX = visualRatio * usableTravel + lensWidth / 2

            ZStack(alignment: .leading) {
                // Miniature page filmstrip
                HStack(spacing: 2) {
                    ForEach(Array(samplePages.enumerated()), id: \.offset) { _, pageIndex in
                        BooksFilmstripThumb(document: document, pageIndex: pageIndex, darkBackground: darkBackground)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                // Bookmark markers along top edge of filmstrip
                let marks = libraryStore.readingState.bookmarks(forBookId: bookId)
                if !marks.isEmpty && pageCount > 1 {
                    ForEach(marks) { mark in
                        let markRatio = CGFloat(mark.pageIndex) / CGFloat(pageCount - 1)
                        let markVisual = direction == .rtl ? (1.0 - markRatio) : markRatio
                        Circle()
                            .fill(mark.ribbonColor.color)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1))
                            .position(x: markVisual * stripWidth, y: 2)
                    }
                    .allowsHitTesting(false)
                }

                // Current position high-contrast lens frame
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.accentColor.opacity(isDragging ? 0.24 : 0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 2.5, y: 1)
                    .frame(width: lensWidth, height: geo.size.height + 4)
                    .position(x: lensX, y: geo.size.height / 2)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let target = pageIndex(forX: value.location.x, width: stripWidth)
                        if !isDragging {
                            isDragging = true
                            onScrubEditing(true)
                        }
                        onScrubChanged(target)
                    }
                    .onEnded { value in
                        let target = pageIndex(forX: value.location.x, width: stripWidth)
                        onScrubChanged(target)
                        isDragging = false
                        onScrubEditing(false)
                    }
            )
        }
        .frame(height: 36)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .shioriGlassCapsule(darkBackground: darkBackground)
        .frame(maxWidth: isRegularWidth ? 540 : .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    private func pageIndex(forX x: CGFloat, width: CGFloat) -> Int {
        guard pageCount > 1 else { return 0 }
        let clamped = min(max(x / max(width, 1), 0), 1)
        let logical = direction == .rtl ? (1.0 - clamped) : clamped
        return min(max(Int((logical * CGFloat(pageCount - 1)).rounded()), 0), pageCount - 1)
    }
}

private struct BooksFilmstripThumb: View {
    let document: EPUBDocument
    let pageIndex: Int
    let darkBackground: Bool

    @State private var thumb: UIImage?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(darkBackground ? Color.white.opacity(0.10) : Color.black.opacity(0.08))
            if let thumb {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: pageIndex) {
            let loaded = await document.loadThumbnail(at: pageIndex, maxDimension: 96)
            guard !Task.isCancelled else { return }
            thumb = loaded
        }
    }
}

// MARK: - Kindle & iBunkoS Bottom Bar (no redundant Trim Margins button)

private struct ReaderBottomBar: View {
    let pageCount: Int
    let direction: ReadingDirection
    let displayedPage: Int
    let slotLabel: String
    let currentPage: Int
    let interactionMode: ReaderInteractionMode
    let isRegularWidth: Bool
    let darkBackground: Bool
    let loupeModeActive: Bool
    let bookId: String
    let onScrubChanged: (Int) -> Void
    let onScrubEditing: (Bool) -> Void
    let onShowThumbnails: () -> Void
    let onToggleLoupe: () -> Void

    @Environment(LibraryStore.self) private var libraryStore

    var body: some View {
        VStack(spacing: 8) {
            if interactionMode == .kindle {
                HStack(spacing: 8) {
                    HUDIconButton(systemName: "list.bullet", label: "ページ一覧", action: onShowThumbnails)

                    sliderRow

                    HUDIconButton(
                        systemName: "plus.magnifyingglass",
                        isActive: loupeModeActive,
                        label: "ルーペ",
                        action: onToggleLoupe
                    )
                }

                let pct = pageCount > 0 ? Int((Double(currentPage + 1) / Double(pageCount) * 100).rounded()) : 0
                Text("P.\(slotLabel)  •  \(pct)%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            } else {
                sliderRow

                ZStack {
                    HStack {
                        Button(action: onShowThumbnails) {
                            Label("ページ一覧", systemImage: "square.grid.3x3")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .foregroundStyle(.primary)

                        Spacer()
                    }

                    Text(slotLabel)
                        .font(.caption.monospacedDigit().weight(.bold))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            if isRegularWidth {
                (darkBackground ? Color(white: 0.10).opacity(0.95) : Color(uiColor: .systemBackground).opacity(0.96))
                    .ignoresSafeArea(edges: .bottom)
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    private var sliderRow: some View {
        HStack(spacing: 10) {
            Text(direction == .rtl ? "\(pageCount)" : "1")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)

            ZStack {
                bookmarkDots
                Slider(
                    value: Binding(
                        get: { Double(displayedPage) },
                        set: { onScrubChanged(Int($0.rounded())) }
                    ),
                    in: 0...Double(max(pageCount - 1, 1)),
                    step: 1,
                    onEditingChanged: onScrubEditing
                )
                .tint(Color.accentColor)
                .environment(\.layoutDirection, direction == .rtl ? .rightToLeft : .leftToRight)
            }
            .frame(height: 36)

            Text(direction == .rtl ? "1" : "\(pageCount)")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    /// Bookmark position dots aligned to the actual UISlider thumb travel range (inset 14pt).
    @ViewBuilder
    private var bookmarkDots: some View {
        let marks = libraryStore.readingState.bookmarks(forBookId: bookId)
        if !marks.isEmpty && pageCount > 1 {
            GeometryReader { trackGeo in
                let thumbInset: CGFloat = 14
                let usableWidth = max(1, trackGeo.size.width - thumbInset * 2)
                ForEach(marks) { mark in
                    let ratio = CGFloat(mark.pageIndex) / CGFloat(max(pageCount - 1, 1))
                    let xPos = direction == .rtl
                        ? thumbInset + usableWidth * (1.0 - ratio)
                        : thumbInset + usableWidth * ratio
                    Circle()
                        .fill(mark.ribbonColor.color)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 1))
                        .position(x: xPos, y: trackGeo.size.height / 2 - 14)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

private struct ScrubPreviewCard: View {
    let thumb: UIImage?
    let page: Int
    let pageCount: Int
    let chapter: String?

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.6))
                if let thumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(4)
                }
            }
            .frame(width: 96, height: 136)

            Text("P.\(page + 1) / \(pageCount)")
                .font(.caption.monospacedDigit().weight(.bold))
            if let chapter {
                Text(chapter)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 160)
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }
}

/// Ensures `prefersStatusBarHidden` updates reliably inside SwiftUI `.fullScreenCover` presentations.
private struct StatusBarHidingBridge: UIViewControllerRepresentable {
    let hidden: Bool

    func makeUIViewController(context: Context) -> HostingStatusBarController {
        let vc = HostingStatusBarController()
        vc.isStatusBarHidden = hidden
        return vc
    }

    func updateUIViewController(_ uiViewController: HostingStatusBarController, context: Context) {
        if uiViewController.isStatusBarHidden != hidden {
            uiViewController.isStatusBarHidden = hidden
            uiViewController.setNeedsStatusBarAppearanceUpdate()
            uiViewController.setNeedsUpdateOfHomeIndicatorAutoHidden()
            uiViewController.parent?.setNeedsStatusBarAppearanceUpdate()
            uiViewController.parent?.setNeedsUpdateOfHomeIndicatorAutoHidden()
            uiViewController.view.window?.rootViewController?.setNeedsStatusBarAppearanceUpdate()
        }
    }

    final class HostingStatusBarController: UIViewController {
        var isStatusBarHidden: Bool = false
        override var prefersStatusBarHidden: Bool { isStatusBarHidden }
        override var prefersHomeIndicatorAutoHidden: Bool { isStatusBarHidden }
        override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            parent?.setNeedsStatusBarAppearanceUpdate()
            parent?.setNeedsUpdateOfHomeIndicatorAutoHidden()
        }
    }
}

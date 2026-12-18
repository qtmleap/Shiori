import ShioriCore
import SwiftUI
import UIKit

struct ReaderLaunchRequest: Identifiable, Hashable {
    let id = UUID()
    let book: MangaItem
    let initialPage: Int?
}

struct ReaderView: View {
    let book: MangaItem
    let initialPage: Int?

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    @State private var document: EPUBDocument?
    @State private var loadError: String?
    @State private var widePageIndices: Set<Int> = []

    @State private var currentPage: Int = 0
    @State private var currentSlotIndex: Int = 0
    @State private var slots: [SpreadSlot] = []
    @State private var containerSize: CGSize = UIScreen.main.bounds.size

    @State private var direction: ReadingDirection = .rtl
    @State private var singleCover: Bool = true
    @State private var spreadShift: Bool = false

    @State private var showHUD: Bool = true
    @State private var loupeModeActive: Bool = false
    @State private var loupeTouchPoint: CGPoint? = nil
    @State private var loupeImage: UIImage? = nil
    @State private var renderRevision: Int = 0

    // Live slider scrubbing preview state
    @State private var isScrubbing: Bool = false
    @State private var scrubPage: Int = 0
    @State private var scrubPreviewThumb: UIImage? = nil

    @State private var showingSettingsSheet = false
    @State private var showingBookmarkSheet = false
    @State private var showingThumbnailsSheet = false

    private var settings: ReaderSettings { libraryStore.settings }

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

    private var activeBookmark: ShioriBookmark? {
        if let slot = currentSlot {
            for p in slot.pageIndices {
                if let mark = libraryStore.bookmark(for: book.id, pageIndex: p) {
                    return mark
                }
            }
        }
        return libraryStore.bookmark(for: book.id, pageIndex: currentPage)
    }

    var body: some View {
        ZStack {
            (settings.backgroundBrightnessDark ? Color.black : Color(uiColor: .systemBackground))
                .ignoresSafeArea()

            // Full-bleed manga canvas outside safe-area GeometryReader so toggling the HUD/status bar never shifts the page frame.
            if let document {
                readerCanvas(document: document, size: containerSize)
                    .ignoresSafeArea()
            }

            GeometryReader { geo in
                ZStack {
                    if document == nil {
                        if let loadError {
                            errorView(message: loadError)
                        } else {
                            ProgressView()
                                .tint(settings.backgroundBrightnessDark ? .white : .gray)
                        }
                    }

                    // Hanging Silk Bookmark Ribbon (しおり紐) — always top-right (consistent with Bookshelf & Thumbnails),
                    // positioned cleanly below the top HUD when HUD is visible, or flush at top edge when HUD is hidden.
                    if let mark = activeBookmark, document != nil {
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
                            .padding(.top, showHUD ? 60 : 0)
                            Spacer()
                        }
                        .ignoresSafeArea(edges: showHUD ? [] : .top)
                        .zIndex(20)
                    }

                    // Magnifying Loupe overlay
                    if let touchPoint = loupeTouchPoint, let loupeImage {
                        LoupeOverlayView(
                            image: loupeImage,
                            touchPoint: touchPoint,
                            containerSize: geo.size,
                            magnification: settings.loupeMagnification
                        )
                    }

                    // Floating slider scrub preview (page thumbnail + page number + chapter)
                    if isScrubbing, let doc = document {
                        VStack {
                            Spacer()
                            scrubPreviewCard(document: doc)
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
                        hudOverlay(document: document)
                            .transition(.opacity)
                    }
                }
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
        .preferredColorScheme(settings.backgroundBrightnessDark ? .dark : .light)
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
            saveCurrentProgress()
        }
        .onChange(of: currentSlotIndex) { _, newIndex in
            guard slots.indices.contains(newIndex) else { return }
            let primary = slots[newIndex].primaryPageIndex
            if currentPage != primary {
                currentPage = primary
                saveCurrentProgress()
            }
        }
        .onChange(of: currentPage) { _, newPage in
            if !isScrubbing {
                scrubPage = newPage
            }
            if settings.layoutMode == .webtoon {
                saveCurrentProgress()
            }
            document?.prefetchPages(around: newPage, radius: 2)
            refreshLoupeImageIfNeeded()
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
    private func readerCanvas(document: EPUBDocument, size: CGSize) -> some View {
        ZStack {
            if settings.layoutMode == .webtoon {
                WebtoonReaderView(
                    document: document,
                    currentPage: $currentPage,
                    marginCropEnabled: settings.marginCropEnabled,
                    colorAdjustment: settings.colorAdjustment,
                    darkBackground: settings.backgroundBrightnessDark
                ) {
                    guard !showingSettingsSheet else { return }
                    withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                }
            } else if settings.transitionStyle == .fade {
                if let slot = currentSlot {
                    slotContentView(slot: slot, document: document)
                        .id("\(slot.id)-\(renderRevision)")
                        .transition(.opacity)
                        .animation(.easeInOut(duration: 0.16), value: currentSlotIndex)
                }
            } else {
                PageCurlContainer(
                    slots: slots,
                    currentSlotIndex: $currentSlotIndex,
                    direction: direction,
                    transitionStyle: settings.transitionStyle,
                    darkBackground: settings.backgroundBrightnessDark,
                    renderRevision: renderRevision
                ) { slot in
                    AnyView(slotContentView(slot: slot, document: document))
                }
                .id("pvc-\(settings.transitionStyle.rawValue)-\(direction.rawValue)-\(isDoublePageActive)-\(singleCover)-\(spreadShift)")
                .ignoresSafeArea()
            }

            if loupeModeActive {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if loupeImage == nil {
                                    refreshLoupeImageIfNeeded()
                                }
                                loupeTouchPoint = value.location
                            }
                            .onEnded { _ in
                                loupeTouchPoint = nil
                            }
                    )
            }
        }
    }

    private func slotContentView(slot: SpreadSlot, document: EPUBDocument) -> some View {
        SlotPageView(
            slot: slot,
            document: document,
            direction: direction,
            marginCropEnabled: settings.marginCropEnabled,
            colorAdjustment: settings.colorAdjustment,
            darkBackground: settings.backgroundBrightnessDark,
            tapZonesEnabled: settings.tapZonesEnabled,
            interactionMode: settings.interactionMode,
            onTapAction: { action in handleTap(action: action) },
            onLongPressLocation: { point, _, renderedImg in
                self.loupeImage = renderedImg
                self.loupeTouchPoint = point
            },
            onLongPressEnded: {
                self.loupeTouchPoint = nil
            }
        )
    }

    @ViewBuilder
    private func quietReadingFooter(document doc: EPUBDocument) -> some View {
        let label = currentSlot?.label(totalPages: doc.pageCount) ?? "\(currentPage + 1) / \(doc.pageCount)"
        let percent = doc.pageCount > 0 ? Int((Double(currentPage + 1) / Double(doc.pageCount) * 100).rounded()) : 0
        let fg: Color = settings.backgroundBrightnessDark ? .white.opacity(0.65) : .secondary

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
            // Apple Books-style centered subtle page number
            VStack {
                Spacer()
                Text(label)
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(fg)
                    .padding(.bottom, 8)
            }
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

    // MARK: - HUD Overlay (44x44pt hit targets, unified button styling, live slider preview & bookmark markers)

    private func hudIconButton(
        systemName: String,
        isActive: Bool = false,
        tint: Color? = nil,
        label: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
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

    private func hudOverlay(document: EPUBDocument?) -> some View {
        VStack(spacing: 0) {
            // Top HUD bar
            HStack(spacing: 4) {
                hudIconButton(systemName: "chevron.left", label: "戻る") {
                    saveCurrentProgress()
                    dismiss()
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(book.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let chapter = document?.chapterTitle(forPage: currentPage) {
                        Text(chapter)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if isDoublePageActive {
                    hudIconButton(
                        systemName: "rectangle.2.swap",
                        isActive: spreadShift,
                        label: "見開きズレ補正"
                    ) {
                        spreadShift.toggle()
                        libraryStore.updatePerBookReaderOptions(
                            bookId: book.id,
                            direction: direction,
                            singleCover: singleCover,
                            spreadShift: spreadShift
                        )
                        rebuildSlots(preservingPage: currentPage)
                    }
                    .help("見開きズレ補正")
                }

                hudIconButton(
                    systemName: "plus.magnifyingglass",
                    isActive: loupeModeActive,
                    label: "ルーペ"
                ) {
                    loupeModeActive.toggle()
                    if loupeModeActive {
                        refreshLoupeImageIfNeeded()
                    } else {
                        loupeTouchPoint = nil
                    }
                }

                hudIconButton(
                    systemName: activeBookmark != nil ? "bookmark.fill" : "bookmark",
                    tint: activeBookmark?.ribbonColor.color,
                    label: "しおり"
                ) {
                    showingBookmarkSheet = true
                }

                hudIconButton(systemName: "slider.horizontal.3", label: "リーダー設定") {
                    showingSettingsSheet = true
                }
                .popover(isPresented: Binding(
                    get: { showingSettingsSheet && isRegularWidth },
                    set: { showingSettingsSheet = $0 }
                ), arrowEdge: .top) {
                    readerSettingsContent
                        .frame(width: 390, height: 510)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                if isRegularWidth {
                    (settings.backgroundBrightnessDark ? Color(white: 0.10).opacity(0.95) : Color(uiColor: .systemBackground).opacity(0.96))
                        .ignoresSafeArea(edges: .top)
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                }
            }

            if loupeModeActive {
                HStack(spacing: 8) {
                    Image(systemName: "plus.magnifyingglass")
                        .foregroundStyle(Color.accentColor)
                    Text("ルーペ")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("終了") {
                        loupeModeActive = false
                        loupeTouchPoint = nil
                    }
                    .font(.caption.weight(.bold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(.regularMaterial)
            }

            Spacer()

            // Bottom scrubber + unified action pills
            if let doc = document {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Text(direction == .rtl ? "\(doc.pageCount)" : "1")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)

                        ZStack {
                            // Bookmark position dots aligned to actual UISlider thumb travel range (inset 14pt)
                            let bookMarks = libraryStore.bookmarks(for: book.id)
                            if !bookMarks.isEmpty && doc.pageCount > 1 {
                                GeometryReader { trackGeo in
                                    let thumbInset: CGFloat = 14
                                    let usableWidth = max(1, trackGeo.size.width - thumbInset * 2)
                                    ForEach(bookMarks) { mark in
                                        let ratio = CGFloat(mark.pageIndex) / CGFloat(max(doc.pageCount - 1, 1))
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

                            Slider(
                                value: Binding(
                                    get: { Double(isScrubbing ? scrubPage : currentPage) },
                                    set: { newVal in
                                        let target = Int(newVal.rounded())
                                        scrubPage = target
                                        updateScrubPreview(pageIndex: target, in: doc)
                                        jumpToPage(target)
                                    }
                                ),
                                in: 0...Double(max(doc.pageCount - 1, 1)),
                                step: 1,
                                onEditingChanged: { editing in
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        isScrubbing = editing
                                    }
                                    if editing {
                                        scrubPage = currentPage
                                        updateScrubPreview(pageIndex: currentPage, in: doc)
                                    }
                                }
                            )
                            .tint(Color.accentColor)
                            .environment(\.layoutDirection, direction == .rtl ? .rightToLeft : .leftToRight)
                        }
                        .frame(height: 36)

                        Text(direction == .rtl ? "1" : "\(doc.pageCount)")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Button {
                            showingThumbnailsSheet = true
                        } label: {
                            Label("ページ一覧", systemImage: "square.grid.3x3")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .foregroundStyle(.primary)

                        Spacer()

                        let baseLabel = currentSlot?.label(totalPages: doc.pageCount) ?? "\(currentPage + 1) / \(doc.pageCount)"
                        let pct = doc.pageCount > 0 ? Int((Double(currentPage + 1) / Double(doc.pageCount) * 100).rounded()) : 0
                        Text(settings.interactionMode == .kindle ? "\(baseLabel)  •  \(pct)%" : baseLabel)
                            .font(.caption.monospacedDigit().weight(.bold))

                        Spacer()

                        let cropOn = libraryStore.settings.marginCropEnabled
                        Button {
                            libraryStore.settings.marginCropEnabled.toggle()
                            libraryStore.saveState()
                            renderRevision += 1
                        } label: {
                            Label("余白カット", systemImage: "crop")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    cropOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial),
                                    in: Capsule()
                                )
                        }
                        .foregroundStyle(cropOn ? .white : .primary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background {
                    if isRegularWidth {
                        RoundedRectangle(
                            cornerRadius: settings.interactionMode == .books ? 22 : 0,
                            style: .continuous
                        )
                        .fill(settings.backgroundBrightnessDark ? Color(white: 0.10).opacity(0.95) : Color(uiColor: .systemBackground).opacity(0.96))
                        .ignoresSafeArea(edges: settings.interactionMode == .books ? [] : .bottom)
                    } else {
                        RoundedRectangle(
                            cornerRadius: settings.interactionMode == .books ? 22 : 0,
                            style: .continuous
                        )
                        .fill(.ultraThinMaterial)
                    }
                }
                .padding(.horizontal, settings.interactionMode == .books ? 12 : 0)
                .padding(.bottom, settings.interactionMode == .books ? 6 : 0)
            }
        }
        .foregroundStyle(.primary)
    }

    private var readerSettingsContent: some View {
        ReaderSettingsSheet(
            settings: $libraryStore.settings,
            bookDirection: $direction,
            singleCover: $singleCover,
            spreadShift: $spreadShift
        ) {
            libraryStore.saveState()
            libraryStore.updatePerBookReaderOptions(
                bookId: book.id,
                direction: direction,
                singleCover: singleCover,
                spreadShift: spreadShift
            )
            UIApplication.shared.isIdleTimerDisabled = libraryStore.settings.keepScreenAwake
            renderRevision += 1
            rebuildSlots(preservingPage: currentPage)
        }
    }

    private func scrubPreviewCard(document: EPUBDocument) -> some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.6))
                if let thumb = scrubPreviewThumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(4)
                }
            }
            .frame(width: 96, height: 136)

            Text("P.\(scrubPage + 1) / \(document.pageCount)")
                .font(.caption.monospacedDigit().weight(.bold))
            if let chapter = document.chapterTitle(forPage: scrubPage) {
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

    private func updateScrubPreview(pageIndex: Int, in document: EPUBDocument) {
        Task.detached(priority: .userInitiated) {
            let thumb = document.thumbnailImage(at: pageIndex, maxDimension: 220)
            await MainActor.run {
                if self.scrubPage == pageIndex {
                    self.scrubPreviewThumb = thumb
                }
            }
        }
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
        guard let url = downloadManager.localURL(for: book),
              FileManager.default.fileExists(atPath: url.path) else {
            loadError = String(localized: "未ダウンロード")
            return
        }

        let result: Result<(EPUBDocument, Set<Int>), Error> = await Task.detached(priority: .userInitiated) {
            do {
                let doc = try EPUBParser.openCached(url: url)
                let initialWide = Set(doc.pages.compactMap { page -> Int? in
                    guard let hint = page.spreadHint, hint.contains("center") else { return nil }
                    return page.id
                })
                return .success((doc, initialWide))
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let (doc, initialWide)):
            self.document = doc
            self.widePageIndices = initialWide
            self.direction = book.preferredDirection ?? doc.metadata.pageProgressionDirection ?? libraryStore.settings.readingDirection
            self.singleCover = book.singleCoverOverride ?? libraryStore.settings.singleCoverPage
            self.spreadShift = book.spreadShiftOverride ?? libraryStore.settings.spreadShift

            let startPage = min(max(initialPage ?? book.currentPage, 0), max(0, doc.pageCount - 1))
            self.currentPage = startPage
            self.scrubPage = startPage
            rebuildSlots(preservingPage: startPage)
            doc.prefetchPages(around: startPage, radius: 3)
            saveCurrentProgress()

            // Detect wide spread pages asynchronously so large 180+ page EPUBs open instantly.
            Task.detached(priority: .utility) {
                let detected = doc.detectWidePageIndices()
                await MainActor.run {
                    guard self.document === doc, detected != self.widePageIndices else { return }
                    self.widePageIndices = detected
                    self.rebuildSlots(preservingPage: self.currentPage)
                }
            }
        case .failure(let error):
            self.loadError = error.localizedDescription
        }
    }

    private func rebuildSlots(preservingPage pageIndex: Int) {
        guard let document else { return }
        let newSlots = SpreadLayoutEngine.buildSlots(
            pageCount: document.pageCount,
            isDoublePage: isDoublePageActive,
            singleCoverPage: singleCover,
            spreadShift: spreadShift,
            widePageIndices: widePageIndices
        )
        self.slots = newSlots
        self.currentSlotIndex = SpreadLayoutEngine.slotIndex(containing: pageIndex, in: newSlots)
    }

    private func jumpToPage(_ pageIndex: Int) {
        guard let document else { return }
        let clamped = min(max(pageIndex, 0), max(0, document.pageCount - 1))
        currentPage = clamped
        if settings.layoutMode == .paged {
            currentSlotIndex = SpreadLayoutEngine.slotIndex(containing: clamped, in: slots)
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
            stepSlot(by: +1)
        case .previousPage:
            stepSlot(by: -1)
        }
    }

    private func stepSlot(by delta: Int) {
        let next = currentSlotIndex + delta
        guard slots.indices.contains(next) else { return }
        currentSlotIndex = next
    }

    private func saveCurrentProgress() {
        guard let document else { return }
        libraryStore.updateReadingProgress(
            bookId: book.id,
            currentPage: currentPage,
            totalPages: document.pageCount
        )
    }

    private func refreshLoupeImageIfNeeded() {
        guard loupeModeActive, let document, let slot = currentSlot else { return }
        let dir = direction
        let crop = settings.marginCropEnabled
        let adj = settings.colorAdjustment
        let dark = settings.backgroundBrightnessDark
        Task.detached(priority: .userInitiated) {
            let rendered = Self.renderSlotImage(
                slot: slot,
                document: document,
                direction: dir,
                marginCrop: crop,
                adjustment: adj,
                darkBackground: dark
            )
            await MainActor.run {
                self.loupeImage = rendered
            }
        }
    }

    nonisolated static func renderSlotImage(
        slot: SpreadSlot,
        document: EPUBDocument,
        direction: ReadingDirection,
        marginCrop: Bool,
        adjustment: ColorAdjustment,
        darkBackground: Bool
    ) -> UIImage? {
        func process(_ pageIndex: Int?) -> UIImage? {
            guard let pageIndex, var img = document.pageImage(at: pageIndex) else { return nil }
            if marginCrop {
                img = ImageProcessor.shared.cropMargins(of: img, cacheKey: "\(document.url.lastPathComponent)-\(pageIndex)")
            }
            if !adjustment.isDefault {
                img = ImageProcessor.shared.apply(adjustment: adjustment, to: img)
            }
            return img
        }

        if slot.isSpread {
            let pair = slot.visualPair(direction: direction)
            return SpreadImageComposer.compose(
                left: process(pair.left),
                right: process(pair.right),
                darkBackground: darkBackground,
                expectedDoublePage: true
            )
        } else {
            return process(slot.primaryPageIndex)
        }
    }
}

private struct SlotPageView: View {
    let slot: SpreadSlot
    let document: EPUBDocument
    let direction: ReadingDirection
    let marginCropEnabled: Bool
    let colorAdjustment: ColorAdjustment
    let darkBackground: Bool
    let tapZonesEnabled: Bool
    let interactionMode: ReaderInteractionMode
    let onTapAction: (ReaderTapAction) -> Void
    let onLongPressLocation: (CGPoint, CGSize, UIImage?) -> Void
    let onLongPressEnded: () -> Void

    @State private var renderedImage: UIImage?

    var body: some View {
        Group {
            if !slot.isSpread,
               document.pages.indices.contains(slot.primaryPageIndex),
               case .text(let title, let body) = document.pages[slot.primaryPageIndex].content {
                ReflowableTextView(
                    title: title,
                    text: body,
                    darkBackground: darkBackground,
                    warmth: colorAdjustment.warmth,
                    onCenterTap: { onTapAction(.toggleHUD) }
                )
            } else {
                let fastCached: UIImage? = (!slot.isSpread && !marginCropEnabled && colorAdjustment.isDefault)
                    ? document.cachedPageImage(at: slot.primaryPageIndex)
                    : nil
                let displayImage = renderedImage ?? fastCached
                ZoomableSpreadView(
                    image: displayImage,
                    backgroundColor: darkBackground ? .black : .systemBackground,
                    tapZonesEnabled: tapZonesEnabled,
                    interactionMode: interactionMode,
                    direction: direction,
                    onTapAction: onTapAction,
                    onLongPressLocation: { point, size in
                        onLongPressLocation(point, size, displayImage)
                    },
                    onLongPressEnded: onLongPressEnded
                )
                .overlay {
                    if displayImage == nil {
                        ProgressView()
                            .tint(darkBackground ? .white : .gray)
                    }
                }
            }
        }
        .task(id: "\(slot.pageIndices)-\(direction.rawValue)-\(marginCropEnabled)-\(colorAdjustment.hashValue)-\(darkBackground)") {
            let s = slot
            let doc = document
            let dir = direction
            let crop = marginCropEnabled
            let adj = colorAdjustment
            let dark = darkBackground
            let img = await Task.detached(priority: .userInitiated) {
                ReaderView.renderSlotImage(
                    slot: s,
                    document: doc,
                    direction: dir,
                    marginCrop: crop,
                    adjustment: adj,
                    darkBackground: dark
                )
            }.value
            self.renderedImage = img
        }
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
            uiViewController.parent?.setNeedsStatusBarAppearanceUpdate()
            uiViewController.view.window?.rootViewController?.setNeedsStatusBarAppearanceUpdate()
        }
    }

    final class HostingStatusBarController: UIViewController {
        var isStatusBarHidden: Bool = false
        override var prefersStatusBarHidden: Bool { isStatusBarHidden }
        override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            setNeedsStatusBarAppearanceUpdate()
            parent?.setNeedsStatusBarAppearanceUpdate()
        }
    }
}

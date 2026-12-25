import ShioriCore
import SwiftUI
import UIKit

extension ReaderView {
    // MARK: - Actions & Lifecycle

    func loadBook() async {
        // Resume from the *live* state: `book` is a snapshot taken when the reader was launched.
        let liveBook = libraryStore.live(book)

        guard let url = downloadManager.localURL(for: liveBook),
              FileManager.default.fileExists(atPath: url.path)
        else {
            loadError = String(localized: "未ダウンロード")
            return
        }

        let result: Result<EPUBDocument, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return try .success(EPUBParser.openCached(url: url))
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
            case let .success(doc):
                let (startPage, state) = ReaderResume.prepare(
                    book: liveBook,
                    document: doc,
                    initialPage: initialPage,
                    libraryStore: libraryStore,
                    textProgressStore: textProgressStore,
                    initialChapterProgress: initialChapterProgress,
                )
                let global = settingsStore.settings
                openedPage = startPage
                hasUserNavigated = false
                hasUnsavedProgressChange = false
                displayedChapterProgress = textProgressStore.progress(forPage: startPage) ?? 0
                document = doc
                widePageIndices = doc.knownWidePageIndices()
                direction = state.preferredDirection ?? doc.metadata.pageProgressionDirection ?? global.readingDirection
                singleCover = state.singleCoverOverride ?? global.singleCoverPage
                spreadShift = state.spreadShiftOverride ?? global.spreadShift

                currentPage = startPage
                scrubPreviewPage = startPage
                rebuildSlots(preservingPage: startPage, force: true)
                openedMaxVisiblePage = currentSlot?.lastPageIndex ?? startPage
                maxVisiblePage = openedMaxVisiblePage ?? startPage
                doc.prefetchPages(around: startPage, radius: 3)
                startWidePageDetection(for: doc)
            case let .failure(error):
                loadError = error.localizedDescription
        }
    }

    /// Header-only (no bitmap decode) spread detection; wide pages found in a batch re-flow the slots.
    func startWidePageDetection(for doc: EPUBDocument) {
        wideDetectTask?.cancel()
        wideDetectTask = Task {
            _ = await doc.detectWidePageIndicesHeaderOnly { batch in
                Task { @MainActor in
                    mergeWidePages(batch)
                }
            }
        }
    }

    func mergeWidePages(_ found: Set<Int>) {
        guard !found.isEmpty, !found.isSubset(of: widePageIndices) else { return }
        widePageIndices.formUnion(found)
        // Wide pages only influence the layout in double-page mode.
        if isDoublePageActive {
            rebuildSlots(preservingPage: currentPage)
        }
    }

    /// Rebuilds `slots`. `slotsRevision` is bumped only when the slot list really changed (or `force`).
    func rebuildSlots(preservingPage pageIndex: Int, force: Bool = false) {
        guard let document else { return }
        let newSlots = SpreadLayoutEngine.buildSlots(
            pageCount: document.pageCount,
            isDoublePage: isDoublePageActive,
            singleCoverPage: singleCover,
            spreadShift: spreadShift,
            widePageIndices: widePageIndices,
            textPageIndices: document.textPageIndices(),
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

    func jumpToPage(_ pageIndex: Int) {
        guard let document else { return }
        let clamped = min(max(pageIndex, 0), max(0, document.pageCount - 1))
        currentPage = clamped
        // A jump leaves the previously visible pages behind.
        maxVisiblePage = clamped
        if settings.layoutMode == .paged {
            currentSlotIndex = SpreadLayoutEngine.slotIndex(containing: clamped, in: slots)
        }
    }

    // MARK: Scrubbing

    func scrubEditing(_ editing: Bool, in doc: EPUBDocument) {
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
            if let target = ReaderScrubbing.commitTarget(previewPage: scrubPreviewPage, currentPage: currentPage) {
                jumpToPage(target)
            }
        }
    }

    func scrubChanged(to target: Int, in doc: EPUBDocument) {
        switch ReaderScrubbing.change(to: target, isScrubbing: isScrubbing, previewPage: scrubPreviewPage) {
            case let .jump(page):
                jumpToPage(page)
            case let .preview(page):
                scrubPreviewPage = page
                updateScrubPreview(page: page, in: doc)
            case .ignore:
                break
        }
    }

    func updateScrubPreview(page: Int, in doc: EPUBDocument) {
        scrubTask?.cancel()
        scrubTask = Task { @MainActor in
            let thumb = await doc.loadThumbnail(at: page, maxDimension: 180)
            guard !Task.isCancelled, isScrubbing, scrubPreviewPage == page else { return }
            scrubPreviewThumb = thumb
        }
    }

    // MARK: Settings

    func toggleMarginCrop() {
        var updated = settingsStore.settings
        updated.marginCropEnabled.toggle()
        settingsStore.settings = updated
        libraryStore.saveSettings()
        controllerBox.controller?.applyMarginCrop(updated.marginCropEnabled)
    }

    func applySettingsCommit(_ commit: ReaderSettingsCommit) {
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

    func hideHUDIfVisible() {
        guard showHUD, !showingSettingsSheet, !isScrubbing else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            showHUD = false
        }
    }

    /// Page-turn policy for the current chrome state (image and text pages alike).
    var pageTurnPolicy: ReaderPageTurnPolicy {
        ReaderPageTurnPolicy.resolve(
            showingSettingsSheet: showingSettingsSheet,
            showHUD: showHUD,
            interactionMode: settings.interactionMode,
        )
    }

    func handleTap(action: ReaderTapAction) {
        // Prevent accidental background page turn while Settings live-preview sheet is open
        guard !showingSettingsSheet else { return }
        let delta: Int
        switch action {
            case .toggleHUD:
                withAnimation(.easeInOut(duration: 0.2)) {
                    showHUD.toggle()
                }
                return
            case .nextPage: delta = +1
            case .previousPage: delta = -1
        }
        // In Kindle mode the top HUD strip covers the toggle zone, so tapping the page while HUD is up only dismisses
        // it. Resolve the policy before hiding the HUD.
        let policy = pageTurnPolicy
        hideHUDIfVisible()
        if policy == .turn {
            // The container owns the page inside a text chapter; it writes `currentSlotIndex` when the slot changes.
            controllerBox.controller?.step(by: delta)
        }
    }

    // MARK: Progress state

    /// A scroll or page turn inside the book (never layout alone).
    func noteUserProgress() {
        hasUserNavigated = true
        markProgressDirtyAndScheduleSave()
    }

    func noteCurrentPageChanged(to newPage: Int) {
        let slot = currentSlot.flatMap { $0.pageIndices.contains(newPage) ? $0 : nil }
        if settings.layoutMode == .paged {
            maxVisiblePage = slot?.lastPageIndex ?? newPage
        } else {
            maxVisiblePage = max(maxVisiblePage, newPage)
        }
        refreshDisplayedChapterProgress()
        guard let openedPage else { return }
        // A rotation can re-pair the opened page into a spread and change the primary page without any navigation.
        let isLayoutShift = slot.map { $0.pageIndices.contains(openedPage) } ?? false
        guard hasUserNavigated || (newPage != openedPage && !isLayoutShift) else { return }
        noteUserProgress()
    }

    /// The slot on screen changed, possibly only by re-layout: a spread may now show the final page.
    func noteVisibleSlotChanged() {
        guard let document, settings.layoutMode == .paged, let slot = currentSlot,
              slot.pageIndices.contains(currentPage) else { return }
        maxVisiblePage = slot.lastPageIndex
        let newlyReachedEnd = openedMaxVisiblePage.map { slot.lastPageIndex > $0 } ?? false
        guard slot.lastPageIndex == document.pageCount - 1, hasUserNavigated || newlyReachedEnd else { return }
        markProgressDirtyAndScheduleSave()
    }

    func isTextPage(_ pageIndex: Int, in doc: EPUBDocument) -> Bool {
        guard doc.pages.indices.contains(pageIndex), case .text = doc.pages[pageIndex].content else { return false }
        return true
    }

    /// The text store and the page container are not observable, so the HUD and the bookmark ribbon read these copies.
    func refreshDisplayedChapterProgress() {
        let entry = textProgressStore.entry(forPage: currentPage)
        let value = entry.map { $0.isAtEnd ? 1 : $0.progress } ?? 0
        let endFlipped = (value >= 1) != (displayedChapterProgress >= 1)
        if endFlipped || abs(value - displayedChapterProgress) >= 1e-5 {
            displayedChapterProgress = value
        }
        let textPage = settings.layoutMode == .paged
            ? controllerBox.controller?.activeTextPageMatch().map {
                DisplayedTextPage(layout: ObjectIdentifier($0.layout), subPageIndex: $0.subPageIndex)
            }
            : nil
        if displayedTextPage != textPage { displayedTextPage = textPage }
    }

    func displayedProgressRatio(document doc: EPUBDocument) -> Double {
        ReaderProgressEvaluator.displayedRatio(
            currentPage: currentPage,
            totalPages: doc.pageCount,
            isTextPage: isTextPage(currentPage, in: doc),
            chapterProgress: displayedChapterProgress,
        )
    }

    // MARK: Saving

    /// Coalesced save: one task per gesture, fired after 1.2s of idle or 5s of continuous movement.
    func markProgressDirtyAndScheduleSave() {
        guard document != nil else { return }
        hasUnsavedProgressChange = true
        lastProgressEventTime = CACurrentMediaTime()
        refreshDisplayedChapterProgress()
        guard progressSaveTask == nil else { return }
        let started = lastProgressEventTime
        progressSaveTask = Task { @MainActor in
            while !Task.isCancelled {
                let remaining = min(lastProgressEventTime + 1.2, started + 5) - CACurrentMediaTime()
                guard remaining > 0 else { break }
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled else { return }
            progressSaveTask = nil
            saveCurrentProgress()
        }
    }

    /// Saves now if there is something to save. Opening a book and closing it again writes nothing.
    func flushProgressSave() {
        progressSaveTask?.cancel()
        progressSaveTask = nil
        guard let document else { return }
        let shouldSave = ReaderProgressEvaluator.shouldSaveOnFlush(
            hasUnsavedChange: hasUnsavedProgressChange,
            isCompleted: libraryStore.live(book).isCompleted,
            pageCount: document.pageCount,
            isTextPage: isTextPage(0, in: document),
            isAtEnd: textProgressStore.isAtEnd(forPage: 0),
        )
        if shouldSave { saveCurrentProgress() }
    }

    func saveCurrentProgress() {
        guard let document else { return }
        let lastPage = max(0, document.pageCount - 1)
        let isPaged = settings.layoutMode == .paged
        let update = ReaderProgressEvaluator.evaluate(ReaderProgressEvaluationInput(
            currentPage: currentPage,
            totalPages: document.pageCount,
            maxVisiblePage: maxVisiblePage,
            isTextPage: isTextPage(currentPage, in: document),
            textEntry: textProgressStore.entry(forPage: currentPage),
            textSnapshot: isPaged ? controllerBox.controller?.currentTextPosition() : nil,
            isPagedMode: isPaged,
            isFinalPageText: isTextPage(lastPage, in: document),
            finalPageEntry: textProgressStore.entry(forPage: lastPage),
        ))
        libraryStore.updateReadingProgress(bookId: book.id, update)
        hasUnsavedProgressChange = false
    }
}

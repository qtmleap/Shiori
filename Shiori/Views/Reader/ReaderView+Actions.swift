import ShioriCore
import SwiftUI
import UIKit

extension ReaderView {
    // MARK: - Actions & Lifecycle

    func loadBook() async {
        // Resume from the *live* state: `book` is a snapshot taken when the reader was launched.
        let liveBook = libraryStore.live(book)
        let state = readingState.state(for: liveBook)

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
                let global = settingsStore.settings
                document = doc
                widePageIndices = doc.knownWidePageIndices()
                direction = state.preferredDirection ?? doc.metadata.pageProgressionDirection ?? global.readingDirection
                singleCover = state.singleCoverOverride ?? global.singleCoverPage
                spreadShift = state.spreadShiftOverride ?? global.spreadShift

                let startPage = min(max(initialPage ?? state.currentPage, 0), max(0, doc.pageCount - 1))
                currentPage = startPage
                scrubPreviewPage = startPage
                rebuildSlots(preservingPage: startPage, force: true)
                doc.prefetchPages(around: startPage, radius: 3)
                saveCurrentProgress()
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
            if scrubPreviewPage != currentPage {
                jumpToPage(scrubPreviewPage)
            }
        }
    }

    func scrubChanged(to target: Int, in doc: EPUBDocument) {
        guard isScrubbing else {
            // Non-drag adjustments (e.g. VoiceOver increment) apply immediately.
            jumpToPage(target)
            return
        }
        guard target != scrubPreviewPage else { return }
        scrubPreviewPage = target
        updateScrubPreview(page: target, in: doc)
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

    func handleTap(action: ReaderTapAction) {
        // Prevent accidental background page turn while Settings live-preview sheet is open
        guard !showingSettingsSheet else { return }
        switch action {
            case .toggleHUD:
                withAnimation(.easeInOut(duration: 0.2)) {
                    showHUD.toggle()
                }
            case .nextPage:
                if showHUD && settings.interactionMode == .kindle {
                    // In Kindle mode the top HUD strip covers the toggle zone, so tapping the page while HUD is up dismisses it
                    // cleanly.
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

    func stepSlot(by delta: Int) {
        let next = currentSlotIndex + delta
        guard slots.indices.contains(next) else { return }
        currentSlotIndex = next
    }

    func scheduleDebouncedProgressSave() {
        progressSaveTask?.cancel()
        progressSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            saveCurrentProgress()
        }
    }

    func flushProgressSave() {
        progressSaveTask?.cancel()
        progressSaveTask = nil
        saveCurrentProgress()
    }

    func saveCurrentProgress() {
        guard let document else { return }
        libraryStore.updateReadingProgress(
            bookId: book.id,
            currentPage: currentPage,
            totalPages: document.pageCount,
        )
    }
}

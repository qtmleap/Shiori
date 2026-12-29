import ShioriCore
import SwiftUI
import UIKit

extension ReaderView {
    func livePageLabel(pageCount: Int) -> String {
        ReaderPageLabel.liveLabel(
            layoutMode: settings.layoutMode,
            scrubPreviewPage: isScrubbing ? scrubPreviewPage : nil,
            currentPage: currentPage,
            currentSlot: currentSlot,
            pageCount: pageCount,
        )
    }

    // MARK: - HUD Overlay (44x44pt hit targets; mode-matched visual style for Books / Kindle / iBunkoS)

    func hudOverlay(document: EPUBDocument?, bookmark: ShioriBookmark?) -> some View {
        let config = settings
        let displayedPage = isScrubbing ? scrubPreviewPage : currentPage
        let pageCount = document?.pageCount ?? 0
        let liveSlotLabel = livePageLabel(pageCount: pageCount)

        return VStack(spacing: 0) {
            ReaderTopBar(
                title: book.displayTitle,
                chapter: document?.chapterTitle(forPage: currentPage),
                slotLabel: pageCount > 0 ? liveSlotLabel : nil,
                interactionMode: config.interactionMode,
                isRegularWidth: isRegularWidth,
                darkBackground: config.backgroundBrightnessDark,
                isDoublePageActive: isDoublePageActive,
                spreadShift: spreadShift,
                showLoupeButton: isLoupeAvailable,
                loupeModeActive: loupeModeActive,
                bookmarkColor: bookmark?.ribbonColor.color,
                hasBookmark: bookmark != nil,
                showingSettings: $showingSettingsSheet,
                onBack: { closeReader() },
                onShowThumbnails: {
                    showingThumbnailsSheet = true
                },
                onToggleSpreadShift: {
                    spreadShift.toggle()
                    libraryStore.updatePerBookReaderOptions(
                        bookId: book.id,
                        direction: direction,
                        singleCover: singleCover,
                        spreadShift: spreadShift,
                    )
                    rebuildSlots(preservingPage: currentPage)
                },
                onToggleLoupe: {
                    loupeModeActive.toggle()
                    if !loupeModeActive {
                        loupe.end()
                    }
                },
                onBookmark: { showBookmarkEditor() },
                onSearch: document?.hasTextPages == true ? { showingTextSearch = true } : nil,
                popoverContent: { readerSettingsContent.frame(width: 390, height: 510) },
            )

            if loupeModeActive, isLoupeAvailable {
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
                if config.interactionMode == .books {
                    BooksThumbnailScrubberPill(
                        document: doc,
                        direction: direction,
                        displayedPage: displayedPage,
                        slotLabel: pageCount > 0 ? liveSlotLabel : nil,
                        isRegularWidth: isRegularWidth,
                        darkBackground: config.backgroundBrightnessDark,
                        bookId: book.id,
                        onScrubChanged: { target in scrubChanged(to: target, in: doc) },
                        onScrubEditing: { editing in scrubEditing(editing, in: doc) },
                    )
                } else {
                    ReaderBottomBar(
                        pageCount: doc.pageCount,
                        direction: direction,
                        // The slider shows the scrub target while dragging, the real page otherwise (no mirrored @State).
                        displayedPage: displayedPage,
                        slotLabel: liveSlotLabel,
                        progressRatio: displayedProgressRatio(document: doc),
                        interactionMode: config.interactionMode,
                        isRegularWidth: isRegularWidth,
                        darkBackground: config.backgroundBrightnessDark,
                        showLoupeButton: isLoupeAvailable,
                        loupeModeActive: loupeModeActive,
                        bookId: book.id,
                        onScrubChanged: { target in scrubChanged(to: target, in: doc) },
                        onScrubEditing: { editing in scrubEditing(editing, in: doc) },
                        onShowThumbnails: { showingThumbnailsSheet = true },
                        onToggleLoupe: {
                            loupeModeActive.toggle()
                            if !loupeModeActive {
                                loupe.end()
                            }
                        },
                    )
                }
            }
        }
        .foregroundStyle(.primary)
    }

    var readerSettingsContent: some View {
        ReaderSettingsSheet(
            bookId: book.id,
            initialSettings: settingsStore.settings,
            initialDirection: direction,
            initialSingleCover: singleCover,
            initialSpreadShift: spreadShift,
            onLiveColorAdjustmentChanged: { adjustment in
                controllerBox.controller?.applyColorAdjustment(adjustment)
            },
            onCommitted: { commit in applySettingsCommit(commit) },
        )
    }
}

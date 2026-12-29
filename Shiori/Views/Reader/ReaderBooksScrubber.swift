import ShioriCore
import SwiftUI
import UIKit

// MARK: - Layout

/// Metrics and page ordering of the Photos-style filmstrip scrubber.
enum BooksScrubberLayout {
    static let inactiveWidth: CGFloat = 22
    static let inactiveHeight: CGFloat = 36
    static let activeWidth: CGFloat = 34
    static let activeHeight: CGFloat = 46
    /// Extra room on both sides of the active page, which pushes its neighbours apart.
    static let activeHorizontalPadding: CGFloat = 6
    static let activeBorderWidth: CGFloat = 2
    static let itemSpacing: CGFloat = 2
    static let containerPadding: CGFloat = 8
    static let containerCornerRadius: CGFloat = 16

    /// Page shown in a slot counted from the left; right-to-left books start at the right end.
    static func pageIndex(forSlot slot: Int, pageCount: Int, direction: ReadingDirection) -> Int {
        direction == .rtl ? (pageCount - 1 - slot) : slot
    }

    /// Page indices from left to right, computed on access instead of being stored.
    static func orderedPages(pageCount: Int, direction: ReadingDirection) -> OrderedPages {
        OrderedPages(pageCount: pageCount, direction: direction)
    }

    /// Yields pages rather than slots, because `ForEach` identity is what `scrollTo` and `scrollPosition` look up:
    /// iterating slots and adding `.id(page)` makes right-to-left books scroll to the mirrored page.
    struct OrderedPages: RandomAccessCollection {
        let pageCount: Int
        let direction: ReadingDirection

        var startIndex: Int {
            0
        }

        var endIndex: Int {
            Swift.max(pageCount, 0)
        }

        subscript(slot: Int) -> Int {
            BooksScrubberLayout.pageIndex(forSlot: slot, pageCount: pageCount, direction: direction)
        }
    }

    /// Margin that lets the first and last page rest in the center, based on the active cell's whole footprint.
    static func centerMargin(forStripWidth width: CGFloat) -> CGFloat {
        max(0, (max(width, 0) - activeWidth - activeHorizontalPadding * 2) / 2)
    }

    static func clampedPage(_ page: Int, pageCount: Int) -> Int {
        min(max(page, 0), max(pageCount - 1, 0))
    }
}

// MARK: - Apple Books Floating Thumbnail Filmstrip Scrubber Pill

struct BooksThumbnailScrubberPill: View {
    let document: EPUBDocument
    let direction: ReadingDirection
    let displayedPage: Int
    let slotLabel: String?
    let isRegularWidth: Bool
    let darkBackground: Bool
    let bookId: String
    let onScrubChanged: (Int) -> Void
    let onScrubEditing: (Bool) -> Void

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
                        in: Capsule(),
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                darkBackground ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                                lineWidth: 0.5,
                            ),
                    )
                    .accessibilityIdentifier("reader.hud.pageLabel")
            }

            GeometryReader { geo in
                BooksPhotosFilmstrip(
                    document: document,
                    direction: direction,
                    displayedPage: displayedPage,
                    stripWidth: geo.size.width,
                    darkBackground: darkBackground,
                    bookId: bookId,
                    onScrubChanged: onScrubChanged,
                    onScrubEditing: onScrubEditing,
                    scrolledPage: displayedPage,
                )
            }
            // The scroll view includes the vertical padding, so shadows are not clipped and all of it is touchable.
            .frame(height: BooksScrubberLayout.activeHeight + BooksScrubberLayout.containerPadding * 2)
            .padding(.horizontal, BooksScrubberLayout.containerPadding)
            .booksScrubberGlass(darkBackground: darkBackground)
            .frame(maxWidth: isRegularWidth ? 540 : .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }
}

// MARK: - Filmstrip

/// Horizontally scrolling strip of every page. The centered page is the active one.
private struct BooksPhotosFilmstrip: View {
    let document: EPUBDocument
    let direction: ReadingDirection
    let displayedPage: Int
    let stripWidth: CGFloat
    let darkBackground: Bool
    let bookId: String
    let onScrubChanged: (Int) -> Void
    let onScrubEditing: (Bool) -> Void

    /// Page nearest the center; starts at `displayedPage`.
    @State var scrolledPage: Int?

    @Environment(LibraryStore.self) private var libraryStore
    @State private var isUserScrolling = false
    /// True while the strip follows the reader or a tap, so that movement is not mistaken for a scrub.
    @State private var isSyncingFromReader = false
    @State private var syncTask: Task<Void, Never>?
    /// The centered page has changed since the scrub began.
    @State private var hasScrubMoved = false
    /// iOS 17 only: a finger is dragging the strip, so the scrub must not end however long it rests.
    @State private var isFallbackDragActive = false
    /// iOS 17 only: ends the scrub once the finger is up and the centered page stops changing.
    @State private var settleTask: Task<Void, Never>?
    @State private var haptics: UISelectionFeedbackGenerator?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: BooksScrubberLayout.itemSpacing) {
                    ForEach(
                        BooksScrubberLayout.orderedPages(pageCount: document.pageCount, direction: direction),
                        id: \.self,
                    ) { page in
                        BooksPhotosFilmstripCell(
                            pageIndex: page,
                            isActive: page == displayedPage,
                            isUserScrolling: isUserScrolling,
                            bookmarkColor: libraryStore.readingState
                                .bookmark(forBookId: bookId, pageIndex: page)?.ribbonColor.color,
                            document: document,
                            darkBackground: darkBackground,
                            onTap: { jump(to: page, proxy: proxy) },
                        )
                    }
                }
                .scrollTargetLayout()
            }
            // `.automatic` would limit how far a flick travels on iPhone.
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .scrollPosition(id: $scrolledPage, anchor: .center)
            .contentMargins(
                .horizontal, BooksScrubberLayout.centerMargin(forStripWidth: stripWidth), for: .scrollContent,
            )
            .onUserScrollChange(
                began: beginScrub,
                ended: {
                    guard isUserScrolling else { return }
                    endScrub()
                    // Cells change width while scrolling, so make sure the final page rests in the center.
                    scroll(to: scrolledPage ?? displayedPage, proxy: proxy, animated: true)
                },
                fallbackDragBegan: fallbackDragBegan,
                fallbackDragEnded: fallbackDragEnded,
            )
            .onAppear { scroll(to: displayedPage, proxy: proxy, animated: false) }
            .onDisappear {
                syncTask?.cancel()
                isFallbackDragActive = false
                // The HUD can be hidden while the strip is still decelerating.
                endScrub()
            }
            .onChange(of: scrolledPage) { _, newValue in
                centeredPageChanged(to: newValue)
            }
            .onChange(of: displayedPage) { _, page in
                guard !isUserScrolling, scrolledPage != page else { return }
                scroll(to: page, proxy: proxy, animated: true)
            }
            .onChange(of: stripWidth) { _, _ in
                guard !isUserScrolling else { return }
                scroll(to: displayedPage, proxy: proxy, animated: false)
            }
            // `orderedPages` already runs left to right; a right-to-left locale must not mirror it again.
            .environment(\.layoutDirection, .leftToRight)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("ページ")
        .accessibilityValue("\(displayedPage + 1) / \(max(document.pageCount, 1))")
        .accessibilityAdjustableAction { adjustDirection in
            let page = displayedPage + (adjustDirection == .increment ? 1 : -1)
            let target = BooksScrubberLayout.clampedPage(page, pageCount: document.pageCount)
            guard target != displayedPage else { return }
            onScrubEditing(true)
            onScrubChanged(target)
            onScrubEditing(false)
        }
    }

    // MARK: User scrolling

    private func beginScrub() {
        guard !isUserScrolling else { return }
        syncTask?.cancel()
        isSyncingFromReader = false
        isUserScrolling = true
        hasScrubMoved = false
        haptics = UISelectionFeedbackGenerator()
        haptics?.prepare()
        onScrubEditing(true)
    }

    private func endScrub() {
        settleTask?.cancel()
        guard isUserScrolling else { return }
        isUserScrolling = false
        // The last centered page can arrive together with the end of the scroll.
        if let scrolledPage {
            onScrubChanged(scrolledPage)
        }
        onScrubEditing(false)
    }

    private func centeredPageChanged(to newValue: Int?) {
        guard let page = newValue else { return }
        if #unavailable(iOS 18.0) {
            // Pointer scrolling moves the strip without a drag.
            if !isSyncingFromReader, page != displayedPage {
                beginScrub()
            }
            scheduleFallbackSettle()
        }
        guard isUserScrolling, page != displayedPage else { return }
        hasScrubMoved = true
        haptics?.selectionChanged()
        haptics?.prepare()
        onScrubChanged(page)
    }

    // MARK: iOS 17 fallback

    private func fallbackDragBegan() {
        guard !isFallbackDragActive else { return }
        isFallbackDragActive = true
        settleTask?.cancel()
        beginScrub()
    }

    private func fallbackDragEnded() {
        guard isFallbackDragActive else { return }
        isFallbackDragActive = false
        scheduleFallbackSettle()
    }

    /// Restarted by every page passed while coasting, so the scrub ends only once the strip rests.
    private func scheduleFallbackSettle() {
        guard isUserScrolling, !isFallbackDragActive else { return }
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            endScrub()
        }
    }

    // MARK: Programmatic scrolling

    private func jump(to page: Int, proxy: ScrollViewProxy) {
        // On iOS 17 a slightly shaky tap also counts as a drag; it is still a tap if the strip has not moved.
        guard page != displayedPage, !(isUserScrolling && hasScrubMoved) else { return }
        endScrub()
        scroll(to: page, proxy: proxy, animated: true)
        // Outside a scrub the reader jumps immediately.
        onScrubChanged(page)
    }

    private func scroll(to page: Int, proxy: ScrollViewProxy, animated: Bool) {
        isSyncingFromReader = true
        withAnimation(animated ? .snappy(duration: 0.20) : nil) {
            if scrolledPage == page {
                proxy.scrollTo(page, anchor: .center)
            } else {
                scrolledPage = page
            }
        }
        syncTask?.cancel()
        syncTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            // The target was resolved before the active cell finished expanding; settle on its final center.
            proxy.scrollTo(page, anchor: .center)
            isSyncingFromReader = false
        }
    }
}

// MARK: - Scroll tracking

extension View {
    /// Reports when the user starts scrolling and when the scroll has come to rest.
    /// iOS 17 has no scroll phases, so it only reports when a finger starts and stops dragging.
    @ViewBuilder
    fileprivate func onUserScrollChange(
        began: @escaping () -> Void,
        ended: @escaping () -> Void,
        fallbackDragBegan: @escaping () -> Void,
        fallbackDragEnded: @escaping () -> Void,
    ) -> some View {
        if #available(iOS 18.0, *) {
            onScrollPhaseChange { _, newPhase in
                if newPhase == .interacting {
                    began()
                } else if newPhase == .idle {
                    ended()
                }
            }
        } else {
            modifier(FallbackDragModifier(began: fallbackDragBegan, ended: fallbackDragEnded))
        }
    }
}

/// `began` and `ended` may each be called more than once per drag.
private struct FallbackDragModifier: ViewModifier {
    let began: () -> Void
    let ended: () -> Void

    /// Also resets when the system cancels the drag, which never calls `onEnded`.
    @GestureState private var isDragging = false

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 1)
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged { _ in began() }
                    .onEnded { _ in ended() },
            )
            .onChange(of: isDragging) { _, dragging in
                if !dragging {
                    ended()
                }
            }
    }
}

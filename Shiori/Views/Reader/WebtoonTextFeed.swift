import ShioriCore
import SwiftUI

/// One continuous feed for books containing text (including interleaved illustrations).
/// The chapter frame provides both the current page and the in-chapter offset. A second
/// scrollPosition binding would also try to keep the top of a tall chapter onscreen during reflow.
struct WebtoonTextFeed<Cell: View>: View {
    let pageCount: Int
    let textPages: Set<Int>
    @Binding var currentPage: Int
    let style: TextReadingStyle
    var layoutOptions: TextLayoutOptions = .init()
    let progressStore: TextProgressStore?
    let onUserScroll: (() -> Void)?
    let cell: (Int) -> Cell
    var onTextProgressChanged: (() -> Void)?
    var onMaxVisiblePageChanged: ((Int) -> Void)?
    var jumpRequest: ReaderJumpRequest?

    @State private var position = WebtoonTextPosition()
    @State private var restoreCheck: Task<Void, Never>?

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0 ..< pageCount, id: \.self) { index in
                            cell(index)
                                .background {
                                    GeometryReader { page in
                                        Color.clear.preference(
                                            key: WebtoonFrames.self,
                                            value: [index: page.frame(in: .scrollView)],
                                        )
                                    }
                                }
                                .id(index)
                        }
                    }
                }
                .overlayPreferenceValue(WebtoonFrames.self) { frames in
                    // Include the viewport even if only its height changed and every cell frame stayed the same.
                    let layout = WebtoonTextPosition.Layout(
                        style: style, viewport: viewport.size, pageCount: pageCount, options: layoutOptions,
                    )
                    let sample = Sample(layout: layout, frames: frames)
                    Color.clear
                        .allowsHitTesting(false)
                        .onChange(of: sample, initial: true) { _, sample in
                            update(sample, proxy: proxy)
                        }
                }
                .simultaneousGesture(DragGesture().onChanged { value in
                    if abs(value.translation.height) > abs(value.translation.width) {
                        position.cancelRestore()
                    }
                })
                .onChange(of: Destination(page: currentPage, request: jumpRequest)) { old, new in
                    if let request = new.request, request != old.request {
                        jump(to: request, proxy: proxy)
                    } else if new.page != old.page, position.jump(to: new.page) {
                        // A thumbnail / slider jump starts at the top. Never echo a page reported by the feed.
                        if !style.vertical, textPages.contains(new.page) {
                            progressStore?.setProgress(0, forPage: new.page)
                        }
                        proxy.scrollTo(new.page, anchor: .top)
                    }
                }
                .onDisappear { restoreCheck?.cancel() }
            }
        }
    }

    private struct Destination: Equatable {
        let page: Int
        let request: ReaderJumpRequest?
    }

    /// Lands on the saved position of a horizontal chapter; a vertical one scrolls sideways inside its own cell.
    private func jump(to request: ReaderJumpRequest, proxy: ScrollViewProxy) {
        let target = request.pageIndex
        let progress = request.chapterProgress ?? 0
        progressStore?.setProgress(progress, forPage: target)
        let isInline = !style.vertical && textPages.contains(target)
        _ = position.jump(to: target, progress: isInline ? progress : 0)
        currentPage = target
        // A measured cell goes straight to the position, since going through its top first races the restore.
        // It is deferred so that the command is not issued inside this view update.
        switch position.aim() {
            case let .scroll(anchor): Task { proxy.scrollTo(target, anchor: anchor) }
            case nil: proxy.scrollTo(target, anchor: .top)
            default: break
        }
        checkRestore(proxy)
    }

    private struct Sample: Equatable {
        let layout: WebtoonTextPosition.Layout
        let frames: [Int: CGRect]
    }

    private func update(_ sample: Sample, proxy: ScrollViewProxy) {
        switch position.update(
            frames: sample.frames, layout: sample.layout, page: currentPage,
            textPages: textPages, store: progressStore,
        ) {
            case let .scroll(anchor):
                proxy.scrollTo(currentPage, anchor: anchor)
                checkRestore(proxy)
            case let .visible(index):
                currentPage = index
                onUserScroll?()
            case .none:
                break
        }
        // Layout settling also writes to the store; only report what follows a scroll.
        if position.hasUserScrolled, position.didChangeTextProgress {
            onTextProgressChanged?()
        }
        if let page = position.takeMaxVisiblePageChange() {
            onMaxVisiblePageChanged?(page)
        }
    }

    /// A restore that SwiftUI dropped or clamped (it can during a resize) reports no further frames, so it is checked
    /// again once the layout had time to settle.
    private func checkRestore(_ proxy: ScrollViewProxy) {
        restoreCheck?.cancel()
        restoreCheck = Task { @MainActor in
            repeat {
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                guard let retry = position.retryRestore() else { return }
                proxy.scrollTo(retry.page, anchor: retry.anchor)
            } while !Task.isCancelled
        }
    }
}

private enum WebtoonFrames: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Non-observable so an offset change never invalidates the feed.
@MainActor
final class WebtoonTextPosition {
    /// Highest page index on screen in the last sample (see `Reading.awaitsEndingEdge` for the final one).
    private(set) var maxVisiblePage = 0
    /// The last sample moved a stored text position noticeably or flipped a chapter's end state.
    private(set) var didChangeTextProgress = false
    /// A drag or a scroll was seen: from here on changes are reading activity, not layout settling.
    private(set) var hasUserScrolled = false

    private var layout: Layout?
    private var page: Int?
    private var pending: Double?
    private var alignedHeight: CGFloat?
    /// Commands repeated for the current restore at `alignedHeight`.
    private var retries = 0
    private static let maxRetries = 3
    private var chapterHeight: CGFloat?
    private var previousFrames: [Int: CGRect] = [:]
    /// The next movement is the result of a scroll command issued here.
    private var ignoresNextScroll = false
    /// Last value counted as a change per page, so that many tiny steps still add up.
    private var baselines: [Int: TextPageProgress] = [:]
    private var reportedMaxVisiblePage: Int?

    /// A drag takes precedence even if a lazy estimate or a clamped offset never reached its target.
    func cancelRestore() {
        pending = nil
        hasUserScrolled = true
    }

    /// Starts a jump into a measured cell (`.none`: already there); `nil` while it still has to be materialized.
    func aim() -> Action? {
        guard let pending, let page, let height = layout?.viewport.height,
              let frame = previousFrames[page], frame.height > 0 else { return nil }
        return restore(pending, frame: frame, height: height)
    }

    /// The restore command to issue again when the latest sample shows it has not landed. Bounded per chapter height.
    func retryRestore() -> (page: Int, anchor: UnitPoint)? {
        guard let target = pending, let page, let height = layout?.viewport.height,
              let frame = previousFrames[page], frame.height > 0 else { return nil }
        let alignment = Self.alignment(target, frame: frame, height: height)
        guard abs(alignment.error) > 1 else { return nil }
        guard retries < Self.maxRetries else {
            // Give up: a restore left pending would keep later scrolling out of page and progress tracking.
            pending = nil
            ignoresNextScroll = false
            return nil
        }
        retries += 1
        ignoresNextScroll = true
        return (page, UnitPoint(x: 0.5, y: alignment.fraction))
    }

    /// Without `progress`, a move to the page already shown is a no-op; with it the position is restored again.
    func jump(to index: Int, progress: Double? = nil) -> Bool {
        guard page != index || progress != nil else { return false }
        page = index
        pending = progress ?? 0
        retries = 0
        alignedHeight = nil
        chapterHeight = nil
        baselines = [:]
        reportedMaxVisiblePage = nil
        return true
    }

    /// `nil` unless the user has scrolled and the highest visible page differs from the last report.
    func takeMaxVisiblePageChange() -> Int? {
        guard hasUserScrolled, reportedMaxVisiblePage != maxVisiblePage else { return nil }
        reportedMaxVisiblePage = maxVisiblePage
        return maxVisiblePage
    }

    func update(
        frames: [Int: CGRect], layout: Layout, page requested: Int,
        textPages: Set<Int>, store: TextProgressStore?,
    ) -> Action {
        didChangeTextProgress = false
        let reading = Reading(frames: frames, layout: layout, textPages: textPages, store: store)
        // A shorter layout can leave the old offset beyond every lazy cell. Scroll to the
        // requested page even with no frames, but wait for the first measurement on initial load.
        let layoutChanged = self.layout != nil && self.layout != layout
        guard reading.height > 0, !frames.isEmpty || layoutChanged else { return .none }
        observe(reading)
        if restartsRestore(reading, page: requested) {
            // First materialize the lazy cell. Its actual height may differ from the estimate.
            return .scroll(.top)
        }
        guard page == requested else { return .none }
        chapterHeight = frames[requested]?.height
        let atEnd = isBottomClamped(frames: frames, last: reading.last, height: reading.height)
        if let pending {
            return settle(pending, page: requested, atEnd: atEnd, in: reading)
        }
        recordFinalChapter(reading, recordsPosition: true)
        return followTopPage(reading, atEnd: atEnd)
    }

    /// Starts a new restore after a layout change or reflow. `true` when the requested cell has to be scrolled to
    /// before it can be measured.
    private func restartsRestore(_ reading: Reading, page requested: Int) -> Bool {
        let inline = !reading.layout.style.vertical && reading.textPages.contains(requested)
        // SwiftUI can report the new style before the text finishes reflowing.
        let measured = reading.frames[requested]?.height
        let reflowed = inline && page == requested && chapterHeight != nil && measured != nil && measured != chapterHeight
        guard layout != reading.layout || reflowed else { return false }
        layout = reading.layout
        page = requested
        pending = inline ? reading.store?.progress(forPage: requested) ?? 0 : 0
        alignedHeight = nil
        retries = 0
        baselines = [:]
        return reading.frames[requested] == nil
    }

    private func settle(_ target: Double, page requested: Int, atEnd: Bool, in reading: Reading) -> Action {
        let action: Action
        if requested == reading.last, atEnd {
            pending = nil
            action = .none
        } else {
            guard let frame = reading.frames[requested], frame.height > 0 else { return .none }
            action = restore(target, frame: frame, height: reading.height)
        }
        // A book that fits on screen never produces another sample, so its end is noted while settling.
        if pending == nil {
            recordFinalChapter(reading, recordsPosition: false)
        }
        return action
    }

    /// Records the position of the chapter at the top of the screen and reports a page change.
    private func followTopPage(_ reading: Reading, atEnd: Bool) -> Action {
        let top = reading.frames.keys.sorted().first { index in
            reading.frames[index].map { $0.minY <= 0 && $0.maxY > 0 } ?? false
        }
        guard let index = top, let frame = reading.frames[index] else { return .none }
        // The final chapter is handled by `recordFinalChapter`.
        if index != reading.last, reading.isInlineText(index), frame.height > reading.height + 1 {
            recordPosition(frame, page: index, in: reading)
        }
        let visible = atEnd ? reading.last : index
        guard page != visible else { return .none }
        page = visible
        chapterHeight = reading.frames[visible]?.height
        return .visible(visible)
    }

    private func observe(_ reading: Reading) {
        let onScreen = reading.frames.filter { _, frame in
            frame.height > 0 && frame.minY < reading.height && frame.maxY > 0
        }
        if let highest = onScreen.keys.filter({ !reading.awaitsEndingEdge($0) }).max() {
            maxVisiblePage = highest
        }
        if !ignoresNextScroll, pending == nil, layout == reading.layout, isPureScroll(to: reading.frames) {
            hasUserScrolled = true
        }
        ignoresNextScroll = false
        previousFrames = reading.frames
    }

    /// Every cell present in both samples kept its height and moved by the same distance (touch, trackpad or
    /// accessibility scrolling). Reflows and late-loading images change heights or move cells unevenly.
    private func isPureScroll(to frames: [Int: CGRect]) -> Bool {
        let shared = frames.compactMap { index, frame in previousFrames[index].map { (old: $0, new: frame) } }
        guard let first = shared.first else { return false }
        let delta = first.new.minY - first.old.minY
        return abs(delta) > 0.5 && shared.allSatisfy { pair in
            abs(pair.new.height - pair.old.height) < 0.5 && abs(pair.new.minY - pair.old.minY - delta) < 0.5
        }
    }

    /// The final chapter is evaluated wherever it is on screen: it may never reach the top of the viewport.
    private func recordFinalChapter(_ reading: Reading, recordsPosition: Bool) {
        guard reading.isInlineText(reading.last), let end = reading.frames[reading.last], end.height > 0 else { return }
        if end.height <= reading.height + 1 {
            recordShortEnd(end, in: reading)
        } else if recordsPosition, end.minY <= 0, end.maxY > 0 {
            recordPosition(end, page: reading.last, in: reading)
        }
    }

    private func recordPosition(_ frame: CGRect, page index: Int, in reading: Reading) {
        guard let store = reading.store else { return }
        let viewport = reading.layout.viewport
        let geometry = TextScrollGeometry(vertical: false, contentSize: frame.size, viewportSize: viewport)
        let progress = geometry.progress(at: CGPoint(x: 0, y: -frame.minY))
        let bottomVisible = reading.showsEndingEdge(frame)
        let value = TextPageProgress(
            progress: progress,
            isAtEnd: bottomVisible || progress >= ReadingProgressMath.webtoonChapterCompletionThreshold,
        )
        let baseline = baselines[index] ?? store.entry(forPage: index)
        store.setProgress(value.progress, isAtEnd: value.isAtEnd, forPage: index)
        if let baseline, baseline.isAtEnd == value.isAtEnd, abs(baseline.progress - value.progress) < 0.005 {
            baselines[index] = baseline
        } else {
            baselines[index] = value
            didChangeTextProgress = true
        }
    }

    /// A final chapter shorter than the screen never scrolls: only its end flag is set, never its position.
    private func recordShortEnd(_ end: CGRect, in reading: Reading) {
        let bottomVisible = reading.showsEndingEdge(end)
        let fitsViewport = reading.frames[0].map { end.maxY - $0.minY <= reading.height + 1 } ?? false
        guard let store = reading.store, bottomVisible || fitsViewport,
              !store.isAtEnd(forPage: reading.last) else { return }
        store.setIsAtEnd(true, forPage: reading.last)
        didChangeTextProgress = true
    }

    private func isBottomClamped(frames: [Int: CGRect], last: Int, height: CGFloat) -> Bool {
        guard last > 0, let end = frames[last], end.height > 0, end.height < height,
              end.maxY <= height + 1, end.maxY > 0 else { return false }
        // A lazy stack can discard the first page. When present, exclude books that fit even during bounce.
        guard let first = frames[0] else { return true }
        return first.minY < 0 && end.maxY - first.minY > height
    }

    /// The anchor that restores `progress` in `frame`, and how far the frame currently is from it.
    private static func alignment(
        _ progress: Double, frame: CGRect, height: CGFloat,
    ) -> (fraction: CGFloat, error: CGFloat) {
        // Aligning the same fraction of the chapter and viewport scrolls by p * (chapter - viewport).
        let fraction = frame.height > height ? CGFloat(progress) : 0
        return (fraction, frame.minY + fraction * (frame.height - height))
    }

    private func restore(_ progress: Double, frame: CGRect, height: CGFloat) -> Action {
        let (fraction, error) = Self.alignment(progress, frame: frame, height: height)
        if abs(error) <= 1 {
            pending = nil
            return .none
        }
        // Ignore stale samples until the command takes effect. A new height needs a new command right away; one that
        // never lands at the same height is repeated by `retryRestore`.
        guard alignedHeight != frame.height else { return .none }
        alignedHeight = frame.height
        retries = 0
        // Short final chapters can be clamped by the end of the book.
        if frame.height < height {
            pending = nil
        }
        ignoresNextScroll = true
        return .scroll(UnitPoint(x: 0.5, y: fraction))
    }
}

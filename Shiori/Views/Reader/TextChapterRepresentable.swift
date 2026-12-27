import ShioriCore
import SwiftUI
import UIKit

/// In-chapter reading progress (0...1) per text page, shared by every slot / cell for one open book.
///
/// Survives slot-controller rebuilds (rotation, spread changes, live style changes) so a chapter reopens at the
/// same proportional position. Reference type on purpose: writes never invalidate SwiftUI views.
@MainActor
final class TextProgressStore {
    private var values: [Int: Double] = [:]
    /// Kept apart from `values`: a chapter can be known to end on screen before any position was written.
    private var endPages: Set<Int> = []

    func progress(forPage pageIndex: Int) -> Double? {
        values[pageIndex]
    }

    func isAtEnd(forPage pageIndex: Int) -> Bool {
        endPages.contains(pageIndex)
    }

    /// `nil` when nothing is known about the page.
    func entry(forPage pageIndex: Int) -> TextPageProgress? {
        guard values[pageIndex] != nil || endPages.contains(pageIndex) else { return nil }
        return TextPageProgress(progress: values[pageIndex] ?? 0, isAtEnd: isAtEnd(forPage: pageIndex))
    }

    /// Moves to a new position. Whether that is the chapter end is unknown here, so the end flag is dropped.
    func setProgress(_ progress: Double, forPage pageIndex: Int) {
        setProgress(progress, isAtEnd: false, forPage: pageIndex)
    }

    func setProgress(_ progress: Double, isAtEnd: Bool, forPage pageIndex: Int) {
        values[pageIndex] = min(max(progress, 0), 1)
        setIsAtEnd(isAtEnd, forPage: pageIndex)
    }

    /// Restores a persisted position. A position already recorded in this reading session wins.
    func seedProgress(_ progress: Double, isAtEnd: Bool = false, forPage pageIndex: Int) {
        guard values[pageIndex] == nil else { return }
        setProgress(progress, isAtEnd: isAtEnd, forPage: pageIndex)
    }

    /// Never touches the stored position.
    func setIsAtEnd(_ isAtEnd: Bool, forPage pageIndex: Int) {
        if isAtEnd {
            endPages.insert(pageIndex)
        } else {
            endPages.remove(pageIndex)
        }
    }
}

/// Position and end-of-chapter state of one text page.
struct TextPageProgress: Equatable {
    var progress: Double
    var isAtEnd: Bool
}

/// SwiftUI host for `TextChapterView` (used by the Webtoon reader for vertical-writing chapters).
struct TextChapterRepresentable: UIViewRepresentable {
    let pageIndex: Int
    let title: String?
    let text: String
    let style: TextReadingStyle
    let palette: TextChapterPalette
    let progressStore: TextProgressStore?
    let onTap: () -> Void
    /// The reader scrolled or paged inside the chapter (never fired by layout alone).
    var onProgressChanged: (() -> Void)?
    var rubyAnnotations: [EPUBRubyAnnotation] = []
    var layoutOptions: TextLayoutOptions = .init()
    /// An explicit move to a position of this chapter.
    var jumpRequest: ReaderJumpRequest?

    /// Remembers the request already applied, so that an old one never pulls the reader back.
    final class Coordinator {
        var appliedJumpID: UUID?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> TextChapterView {
        let view = TextChapterView(frame: .zero)
        let pageIndex = pageIndex
        wire(view, pageIndex: pageIndex)
        // The progress store already holds the target of any jump made before this view existed.
        context.coordinator.appliedJumpID = jumpRequest?.id
        view.render(content, progress: progressStore?.progress(forPage: pageIndex) ?? 0)
        return view
    }

    func updateUIView(_ view: TextChapterView, context: Context) {
        view.onTap = { _ in onTap() }
        wire(view, pageIndex: pageIndex)
        if let jumpRequest, jumpRequest.pageIndex == pageIndex, jumpRequest.id != context.coordinator.appliedJumpID {
            context.coordinator.appliedJumpID = jumpRequest.id
            view.render(content, progress: jumpRequest.chapterProgress ?? 0)
        } else {
            view.render(content)
        }
    }

    private func wire(_ view: TextChapterView, pageIndex: Int) {
        let onProgressChanged = onProgressChanged
        view.onProgressChange = { [weak progressStore, weak view] progress in
            progressStore?.setProgress(progress, isAtEnd: view?.isAtEnd == true, forPage: pageIndex)
            onProgressChanged?()
        }
        // Layout-driven: records the flag only, so merely showing a chapter is not reading activity.
        view.onEndStateChange = { [weak progressStore] isAtEnd in
            progressStore?.setIsAtEnd(isAtEnd, forPage: pageIndex)
        }
    }

    private var content: TextChapterView.Content {
        TextChapterView.Content(
            title: title, body: text, style: style, palette: palette, rubyAnnotations: rubyAnnotations,
            layoutOptions: layoutOptions,
        )
    }
}

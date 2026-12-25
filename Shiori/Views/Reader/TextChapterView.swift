import ShioriCore
import UIKit
import WebKit

/// One text chapter rendered by WebKit as static, script-free HTML.
///
/// - Vertical (縦書き): `writing-mode: vertical-rl`, columns flow right to left, the chapter scrolls horizontally and
///   opens at its right edge. Horizontal (横書き): normal top-to-bottom scrolling.
/// - Content JavaScript is disabled, a CSP blocks every subresource and any navigation but the initial
///   `about:blank` document is cancelled, so book text can never load or run anything.
/// - Reading progress (0...1) is kept across rotation, resize and live style changes.
final class TextChapterView: UIView, WKNavigationDelegate, UIGestureRecognizerDelegate {
    struct Content: Equatable {
        var title: String?
        var body: String
        var style: TextReadingStyle
        var palette: TextChapterPalette
        var rubyAnnotations: [EPUBRubyAnnotation] = []
    }

    /// Distance past the chapter edge that turns into a chapter change when the drag ends.
    static let overscrollThreshold: CGFloat = 64

    /// Single tap at a point in this view.
    var onTap: ((CGPoint) -> Void)?
    /// `true` = dragged past the end of the chapter (go to next), `false` = past the start (go to previous).
    var onBoundaryOverscroll: ((Bool) -> Void)?
    /// Reading progress (0...1) after user scrolling or paging.
    var onProgressChange: ((Double) -> Void)?
    /// The end of the chapter came on screen or left it (also reported by layout, without user input).
    var onEndStateChange: ((Bool) -> Void)?
    /// `nil` until the chapter has been loaded and laid out, so the first evaluation is always reported.
    private(set) var isAtEnd: Bool?

    /// Shared, never-persisted website data store (one web content process for every chapter view).
    private static let dataStore = WKWebsiteDataStore.nonPersistent()

    let webView: WKWebView
    private(set) var content: Content?
    /// Last known reading progress, updated while the user scrolls.
    private(set) var progress: Double = 0
    /// Progress to re-apply while WebKit settles the layout (load, resize, style change). Cleared by user drags.
    private var pendingProgress: Double?
    private var isLoaded = false
    private var lastBoundsSize: CGSize = .zero
    private var observations: [NSKeyValueObservation] = []

    override init(frame: CGRect) {
        webView = WKWebView(frame: .zero, configuration: Self.makeConfiguration())
        super.init(frame: frame)
        configureWebView()
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.dataDetectorTypes = []
        configuration.allowsInlineMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.suppressesIncrementalRendering = true
        return configuration
    }

    private func configureWebView() {
        webView.navigationDelegate = self
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        webView.isOpaque = false
        webView.alpha = 0
        let scroll = webView.scrollView
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.isDirectionalLockEnabled = true
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.decelerationRate = .normal
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 1
        scroll.bouncesZoom = false
        scroll.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
        addSubview(webView)

        observations = [
            scroll.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.contentOffsetChanged() }
            },
            scroll.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.contentSizeChanged() }
            },
        ]
    }

    // MARK: Rendering

    /// Renders `content`; a no-op when nothing changed. Keeps the reading position (pass `progress` to override).
    func render(_ content: Content, progress target: Double? = nil) {
        if let target { progress = min(max(target, 0), 1) }
        guard content != self.content else {
            if target != nil {
                pendingProgress = progress
                applyPendingProgress()
            }
            return
        }
        self.content = content
        backgroundColor = content.palette.background
        webView.backgroundColor = content.palette.background
        webView.scrollView.backgroundColor = content.palette.background
        configureScrollAxis(vertical: content.style.vertical)
        pendingProgress = progress
        isLoaded = false
        isAtEnd = nil
        webView.alpha = 0
        let html = TextChapterRenderer.html(
            title: content.title,
            body: content.body,
            rubyAnnotations: content.rubyAnnotations,
            style: content.style,
            palette: content.palette,
        )
        webView.loadHTMLString(html, baseURL: nil)
    }

    /// Positions the chapter at its start (`atEnd == false`) or end, e.g. when arriving from a neighbour chapter.
    func moveToBoundary(atEnd: Bool) {
        progress = atEnd ? 1 : 0
        onProgressChange?(progress)
        pendingProgress = progress
        applyPendingProgress()
        updateEndState()
    }

    /// No-op until WebKit has laid the chapter out: an unmeasured chapter would look like it fits the viewport.
    private func updateEndState() {
        let geometry = geometry
        guard isLoaded, geometry.viewportSize.width > 0, geometry.viewportSize.height > 0,
              geometry.contentSize.width > 0, geometry.contentSize.height > 0 else { return }
        let atEnd = geometry.fitsInViewport || progress >= ReadingProgressMath.webtoonChapterCompletionThreshold
        guard atEnd != isAtEnd else { return }
        isAtEnd = atEnd
        onEndStateChange?(atEnd)
    }

    private func configureScrollAxis(vertical: Bool) {
        let scroll = webView.scrollView
        scroll.alwaysBounceHorizontal = vertical
        scroll.alwaysBounceVertical = !vertical
    }

    var geometry: TextScrollGeometry {
        TextScrollGeometry(
            vertical: content?.style.vertical ?? true,
            contentSize: webView.scrollView.contentSize,
            viewportSize: webView.scrollView.bounds.size,
        )
    }

    /// `true` while the horizontal-text chapter is scrolled to its very top (used to allow swipe-down dismiss).
    var isAtVerticalTop: Bool {
        let scroll = webView.scrollView
        return scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 4
    }

    // MARK: Layout & position tracking

    override func layoutSubviews() {
        super.layoutSubviews()
        webView.frame = bounds
        if bounds.size != lastBoundsSize {
            if lastBoundsSize != .zero, isLoaded { pendingProgress = progress }
            lastBoundsSize = bounds.size
            applyPendingProgress()
        }
        updateEndState()
    }

    private func contentOffsetChanged() {
        guard isLoaded, pendingProgress == nil else { return }
        let scroll = webView.scrollView
        guard scroll.isTracking || scroll.isDragging || scroll.isDecelerating else { return }
        progress = geometry.progress(at: scroll.contentOffset)
        updateEndState()
        onProgressChange?(progress)
    }

    /// Reflow (fonts settling, safe-area / HUD changes) keeps the proportional position unless the user is scrolling.
    private func contentSizeChanged() {
        let scroll = webView.scrollView
        if isLoaded, pendingProgress == nil, !scroll.isTracking, !scroll.isDecelerating {
            pendingProgress = progress
        }
        applyPendingProgress()
        updateEndState()
    }

    private func applyPendingProgress() {
        guard isLoaded, let target = pendingProgress else { return }
        let geometry = geometry
        guard geometry.viewportSize.width > 0, geometry.viewportSize.height > 0 else { return }
        webView.scrollView.setContentOffset(geometry.offset(for: target), animated: false)
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
            case .began:
                pendingProgress = nil
            case .ended:
                let scroll = webView.scrollView
                let geometry = geometry
                let offset = scroll.contentOffset
                let threshold = Self.overscrollThreshold
                let position = geometry.vertical ? -offset.x : offset.y
                let start = geometry.vertical ? -geometry.maxOffset : 0
                let end = geometry.vertical ? 0 : geometry.maxOffset
                // `position` grows in reading order on both axes.
                if position > end + threshold {
                    onBoundaryOverscroll?(true)
                } else if position < start - threshold {
                    onBoundaryOverscroll?(false)
                }
            default:
                break
        }
    }

    // MARK: Paging

    /// Scrolls one screenful in reading order. `.notReady` while loading or laying out (the caller must consume the
    /// tap rather than skip the chapter), `.atBoundary` when already at that end of the chapter.
    @discardableResult
    func page(forward: Bool) -> TextPageTurnResult {
        let scroll = webView.scrollView
        let geometry = geometry
        guard isLoaded, geometry.viewportSize.width > 0, geometry.viewportSize.height > 0 else { return .notReady }
        guard let target = geometry.pagedOffset(from: scroll.contentOffset, forward: forward) else {
            return .atBoundary
        }
        pendingProgress = nil
        scroll.setContentOffset(target, animated: true)
        progress = geometry.progress(at: target)
        updateEndState()
        onProgressChange?(progress)
        return .scrolled
    }

    // MARK: Taps

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        onTap?(gesture.location(in: self))
    }

    /// WebKit installs its own tap recognizers; never let them swallow ours.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer,
    ) -> Bool {
        true
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
    ) async -> WKNavigationActionPolicy {
        Self.allowsNavigation(
            type: navigationAction.navigationType,
            isMainFrame: navigationAction.targetFrame?.isMainFrame == true,
            url: navigationAction.request.url,
        ) ? .allow : .cancel
    }

    /// Only the initial `loadHTMLString(_:baseURL: nil)` document (`about:blank`, main frame) may load.
    nonisolated static func allowsNavigation(type: WKNavigationType, isMainFrame: Bool, url: URL?) -> Bool {
        type == .other && isMainFrame && (url?.absoluteString ?? "about:blank") == "about:blank"
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        isLoaded = true
        applyPendingProgress()
        updateEndState()
        UIView.animate(withDuration: 0.12) { webView.alpha = 1 }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let content else { return }
        self.content = nil
        render(content)
    }
}

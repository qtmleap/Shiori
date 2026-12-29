import ShioriCore
import SwiftUI
import UIKit

/// What a slot shows on top of its pages: nothing, the spinner or the retry view.
enum ReaderSlotLoadStatus: Equatable {
    case loaded
    case loading
    case failed

    struct Page {
        var isText = false
        var hasImage = false
        var didFail = false
    }

    /// Text pages never count. A failed page of a spread is reported once the other page has finished.
    static func resolve(pages: [Page]) -> Self {
        let missing = pages.filter { !$0.isText && !$0.hasImage }
        guard !missing.isEmpty else { return .loaded }
        return missing.allSatisfy(\.didFail) ? .failed : .loading
    }
}

// MARK: - Slot view controller

/// Pure-UIKit reader slot: a zoomable `UIScrollView` holding one or two page surfaces side by side
/// (RTL/LTR order), a gutter shadow between them, GPU colour overlays and `contentsRect` margin crop.
/// No SwiftUI hosting, no CPU bitmap composition.
final class ReaderSlotViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    final class PageState {
        let pageIndex: Int
        let isText: Bool
        let surface = ReaderPageSurfaceView()
        var image: UIImage?
        var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        /// The page could not be decoded; cleared by a retry.
        var didFail = false
        var isHiRes = false
        var cropRequested = false

        init(pageIndex: Int, isText: Bool) {
            self.pageIndex = pageIndex
            self.isText = isText
        }
    }

    let slotIndex: Int
    let slot: SpreadSlot
    let document: EPUBDocument
    private(set) var configuration: ReaderSlotConfiguration

    var onTapAction: ((ReaderTapAction) -> Void)?
    var onLongPressChanged: ((CGPoint, CGSize, UIImage?) -> Void)?
    var onLongPressEnded: (() -> Void)?
    /// `(slotIndex, isZoomed)`; only fired for the visible slot (and when a zoomed slot is reset).
    var onZoomStateChanged: ((Int, Bool) -> Void)?
    var onDidBecomeVisible: ((Int) -> Void)?

    let scrollView = UIScrollView()
    let contentView = UIView()
    let gutterLayer = CAGradientLayer()
    let spinner = UIActivityIndicatorView(style: .medium)
    let loadErrorView = UIView()
    private let loadErrorIcon = UIImageView(image: UIImage(systemName: "exclamationmark.triangle"))
    let loadErrorLabel = UILabel()
    let retryButton = UIButton(configuration: .borderedProminent())
    /// Decodes `(pageIndex, maxPixelDimension, isForeground)`; tests replace it to make a page fail.
    var loadPageImage: (Int, CGFloat, Bool) async -> UIImage?

    // Text chapters: the page of the chapter shown here (see `ReaderSlotViewController+Text`).
    var textPageView: PaginatedTextPageView?
    var textLayout: TextChapterLayout?
    var textPageIndex = 0
    /// Reflow generation `textLayout` belongs to.
    var textGeneration = 0

    var pageStates: [PageState] = []
    var loadTasks: [Int: (task: Task<Void, Never>, foreground: Bool)] = [:]
    var hiResTask: Task<Void, Never>?
    var isVisible = false
    var isZoomedReported = false
    var lastLayoutSize: CGSize = .zero
    var loupeSnapshot: UIImage?

    var pageIndices: [Int] {
        slot.pageIndices
    }

    var isZoomed: Bool {
        isViewLoaded && scrollView.zoomScale > 1.02
    }

    var canBeginSwipeDownDismiss: Bool {
        isViewLoaded && !isZoomed
    }

    init(slotIndex: Int, slot: SpreadSlot, document: EPUBDocument, configuration: ReaderSlotConfiguration) {
        self.slotIndex = slotIndex
        self.slot = slot
        self.document = document
        self.configuration = configuration
        loadPageImage = { pageIndex, maxPixel, isForeground in
            await document.loadPageImage(at: pageIndex, maxPixelDimension: maxPixel, isForeground: isForeground)
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTasks.values.forEach { $0.task.cancel() }
        hiResTask?.cancel()
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        edgesForExtendedLayout = .all
        extendedLayoutIncludesOpaqueBars = true
        additionalSafeAreaInsets = .zero

        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4.5
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)

        buildPages()

        gutterLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(0.24).cgColor,
            UIColor.clear.cgColor,
        ]
        gutterLayer.locations = [0, 0.5, 1]
        gutterLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gutterLayer.endPoint = CGPoint(x: 1, y: 0.5)
        gutterLayer.zPosition = 10
        gutterLayer.isHidden = pageStates.count < 2
        gutterLayer.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        contentView.layer.addSublayer(gutterLayer)

        spinner.hidesWhenStopped = true
        view.addSubview(spinner)
        installLoadErrorView()

        installGestures()
        applyConfigurationVisuals()
        refreshPlaceholders()
        if isTextSlot {
            updateTextAppearance()
        } else {
            configureImageAccessibility()
        }
        startLoading(foreground: false)
    }

    private func installLoadErrorView() {
        loadErrorIcon.preferredSymbolConfiguration = .init(textStyle: .title2)

        loadErrorLabel.text = String(localized: "ページの読み込みに失敗しました")
        loadErrorLabel.font = .preferredFont(forTextStyle: .subheadline)
        loadErrorLabel.adjustsFontForContentSizeCategory = true
        loadErrorLabel.numberOfLines = 0
        loadErrorLabel.textAlignment = .center

        retryButton.configuration?.title = String(localized: "再読み込み")
        retryButton.configuration?.image = UIImage(systemName: "arrow.clockwise")
        retryButton.configuration?.imagePadding = 6
        retryButton.configuration?.cornerStyle = .capsule
        retryButton.accessibilityIdentifier = "reader.page.retry"
        retryButton.addTarget(self, action: #selector(retryFailedPages), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [loadErrorIcon, loadErrorLabel, retryButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        loadErrorView.isHidden = true
        loadErrorView.layer.cornerRadius = 12
        loadErrorView.accessibilityIdentifier = "reader.page.error"
        loadErrorView.translatesAutoresizingMaskIntoConstraints = false
        loadErrorView.addSubview(stack)
        view.addSubview(loadErrorView)
        NSLayoutConstraint.activate([
            loadErrorView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadErrorView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            loadErrorView.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
            stack.topAnchor.constraint(equalTo: loadErrorView.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: loadErrorView.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: loadErrorView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: loadErrorView.trailingAnchor, constant: -16),
            retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    /// VoiceOver reads the slot as one image; its page surfaces carry no information of their own.
    private func configureImageAccessibility() {
        scrollView.isAccessibilityElement = true
        scrollView.accessibilityTraits = .image
        let numbers = pageIndices.map { String($0 + 1) }.joined(separator: "-")
        scrollView.accessibilityLabel = String(localized: "\(numbers)ページ")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisible = true
        startLoading(foreground: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onDidBecomeVisible?(slotIndex)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isVisible = false
        if scrollView.zoomScale != 1 {
            scrollView.setZoomScale(1, animated: false)
            centerContent()
        }
        reportZoomIfNeeded(force: true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollView.frame = view.bounds
        textPageView?.frame = view.bounds
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        if view.bounds.size != lastLayoutSize {
            lastLayoutSize = view.bounds.size
            layoutPages()
        }
    }

    // MARK: Configuration (cheap, safe at 60 fps)

    func configure(_ new: ReaderSlotConfiguration) {
        let old = configuration
        configuration = new
        guard isViewLoaded else { return }
        if old.darkBackground != new.darkBackground {
            applyConfigurationVisuals()
        }
        if old.marginCropEnabled != new.marginCropEnabled {
            applyMarginCrop(new.marginCropEnabled)
        }
        if old.colorAdjustment != new.colorAdjustment {
            applyColorAdjustment(new.colorAdjustment)
        }
    }

    /// Instantly re-applies brightness / contrast / grayscale / invert / warmth. Pure layer property updates.
    func applyColorAdjustment(_ adjustment: ColorAdjustment) {
        configuration.colorAdjustment = adjustment
        guard isViewLoaded else { return }
        for state in pageStates where !state.isText {
            state.surface.apply(adjustment)
        }
        updateTextAppearance()
    }

    /// Toggles the zero-copy margin crop (`CALayer.contentsRect`).
    func applyMarginCrop(_ enabled: Bool) {
        configuration.marginCropEnabled = enabled
        guard isViewLoaded else { return }
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        var needsLayout = false
        for state in pageStates where !state.isText {
            let previous = state.crop
            if enabled {
                state.crop = cachedCrop(for: state) ?? full
                requestCropIfNeeded(for: state)
            } else {
                state.crop = full
            }
            state.surface.setNormalizedCrop(state.crop)
            if previous != state.crop {
                needsLayout = true
            }
        }
        if needsLayout {
            layoutPages()
        }
    }

    func applyConfigurationVisuals() {
        let background: UIColor = configuration.darkBackground ? .black : .systemBackground
        view.backgroundColor = background
        scrollView.backgroundColor = background
        spinner.color = configuration.darkBackground ? .white : .gray
        // Opaque, so the text stays readable over the page of a spread that did load.
        loadErrorView.backgroundColor = background
        let ink: UIColor = configuration.darkBackground ? .white.withAlphaComponent(0.85) : .secondaryLabel
        loadErrorIcon.tintColor = ink
        loadErrorLabel.textColor = ink
        updateTextAppearance()
        for state in pageStates where !state.isText {
            state.surface.apply(configuration.colorAdjustment)
        }
    }
}

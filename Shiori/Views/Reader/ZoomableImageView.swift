import ShioriCore
import SwiftUI
import UIKit

// MARK: - Configuration

/// Everything a slot view controller needs to know that can change while it is alive.
struct ReaderSlotConfiguration: Equatable {
    var direction: ReadingDirection
    var darkBackground: Bool
    var marginCropEnabled: Bool
    var colorAdjustment: ColorAdjustment
    var tapZonesEnabled: Bool
    var interactionMode: ReaderInteractionMode
}

// MARK: - Page surface (one page image + GPU colour overlays)

/// One page of a slot: a `UIImageView` plus a stack of lightweight `CALayer` overlays that emulate
/// `ColorAdjustment` (brightness / contrast / grayscale / invert / warmth) entirely on the GPU compositor.
/// Changing a slider only flips layer opacity/colour, so it tracks at 60 fps with no bitmap re-render.
///
/// Layer order (bottom -> top) mirrors the old CoreImage chain: contrast, grayscale, brightness, invert, warmth.
final class ReaderPageSurfaceView: UIView {
    let imageView = UIImageView()

    private let contrastBoost = CALayer()   // image copy, overlay blend: S-curve (contrast > 1)
    private let contrastDim = CALayer()     // 50% grey, alpha = 1 - contrast (contrast < 1)
    private let grayscale = CALayer()       // grey, saturation blend -> luminosity-preserving desaturation
    private let brightness = CALayer()      // white / black, alpha = |brightness|
    private let invert = CALayer()          // white, difference blend -> 1 - c
    private let warmth = CALayer()          // multiply by (1, 1-0.12s, 1-0.38s)

    private var overlays: [CALayer] { [contrastBoost, contrastDim, grayscale, brightness, invert, warmth] }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        imageView.contentMode = .scaleToFill
        imageView.isUserInteractionEnabled = false
        addSubview(imageView)

        contrastBoost.compositingFilter = "overlayBlendMode"
        contrastBoost.contentsGravity = .resize
        contrastDim.backgroundColor = UIColor(white: 0.5, alpha: 1).cgColor
        grayscale.backgroundColor = UIColor(white: 0.5, alpha: 1).cgColor
        grayscale.compositingFilter = "saturationBlendMode"
        invert.backgroundColor = UIColor.white.cgColor
        invert.compositingFilter = "differenceBlendMode"
        warmth.compositingFilter = "multiplyBlendMode"

        for layer in overlays {
            layer.isHidden = true
            layer.actions = ["hidden": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull(),
                             "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "contentsRect": NSNull()]
            self.layer.addSublayer(layer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageView.frame = bounds
        for layer in overlays {
            layer.frame = bounds
        }
        CATransaction.commit()
    }

    /// Sets the bitmap and its zero-copy crop (`contentsRect`, 0...1, top-left origin).
    func setImage(_ image: UIImage?, normalizedCrop: CGRect) {
        imageView.image = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageView.layer.contentsRect = normalizedCrop
        contrastBoost.contents = image?.cgImage
        contrastBoost.contentsRect = normalizedCrop
        CATransaction.commit()
    }

    func setNormalizedCrop(_ crop: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageView.layer.contentsRect = crop
        contrastBoost.contentsRect = crop
        CATransaction.commit()
    }

    func apply(_ adjustment: ColorAdjustment) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let contrast = CGFloat(adjustment.contrast)
        contrastBoost.isHidden = !(contrast > 1.005)
        contrastBoost.opacity = Float(min(max(contrast - 1, 0), 1))
        contrastDim.isHidden = !(contrast < 0.995)
        contrastDim.opacity = Float(min(max(1 - contrast, 0), 1))

        grayscale.isHidden = !adjustment.grayscale

        let b = CGFloat(adjustment.brightness)
        brightness.isHidden = abs(b) < 0.005
        brightness.backgroundColor = (b > 0 ? UIColor.white : UIColor.black).cgColor
        brightness.opacity = Float(min(abs(b), 1))

        invert.isHidden = !adjustment.invertColors

        if adjustment.warmth > 0.01 {
            let s = CGFloat(min(max(adjustment.warmth, 0), 0.85))
            warmth.backgroundColor = UIColor(red: 1.0, green: 1.0 - 0.12 * s, blue: 1.0 - 0.38 * s, alpha: 1).cgColor
            warmth.isHidden = false
        } else {
            warmth.isHidden = true
        }
    }
}

// MARK: - Slot view controller

/// Pure-UIKit reader slot: a zoomable `UIScrollView` holding one or two page surfaces side by side
/// (RTL/LTR order), a gutter shadow between them, GPU colour overlays and `contentsRect` margin crop.
/// No SwiftUI hosting, no CPU bitmap composition.
final class ReaderSlotViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private final class PageState {
        let pageIndex: Int
        let isText: Bool
        let surface = ReaderPageSurfaceView()
        var image: UIImage?
        var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        var isHiRes = false
        var cropRequested = false

        init(pageIndex: Int, isText: Bool) {
            self.pageIndex = pageIndex
            self.isText = isText
        }
    }

    let slotIndex: Int
    let slot: SpreadSlot
    private let document: EPUBDocument
    private(set) var configuration: ReaderSlotConfiguration

    var onTapAction: ((ReaderTapAction) -> Void)?
    var onLongPressChanged: ((CGPoint, CGSize, UIImage?) -> Void)?
    var onLongPressEnded: (() -> Void)?
    /// `(slotIndex, isZoomed)`; only fired for the visible slot (and when a zoomed slot is reset).
    var onZoomStateChanged: ((Int, Bool) -> Void)?
    var onDidBecomeVisible: ((Int) -> Void)?

    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let gutterLayer = CAGradientLayer()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var textView: UITextView?

    private var pageStates: [PageState] = []
    private var loadTasks: [Int: (task: Task<Void, Never>, foreground: Bool)] = [:]
    private var hiResTask: Task<Void, Never>?
    private var isVisible = false
    private var isZoomedReported = false
    private var lastLayoutSize: CGSize = .zero
    private var loupeSnapshot: UIImage?

    var pageIndices: [Int] { slot.pageIndices }
    var isZoomed: Bool { isViewLoaded && scrollView.zoomScale > 1.02 }
    var canBeginSwipeDownDismiss: Bool {
        guard isViewLoaded else { return false }
        if isZoomed { return false }
        if let tv = textView {
            return tv.contentOffset.y <= -tv.adjustedContentInset.top + 4
        }
        return true
    }

    init(slotIndex: Int, slot: SpreadSlot, document: EPUBDocument, configuration: ReaderSlotConfiguration) {
        self.slotIndex = slotIndex
        self.slot = slot
        self.document = document
        self.configuration = configuration
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
            UIColor.clear.cgColor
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

        installGestures()
        applyConfigurationVisuals()
        refreshPlaceholders()
        startLoading(foreground: false)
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
        textView?.frame = view.bounds
        updateTextInsets()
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
        if textView != nil { updateTextAppearance() }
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
            if previous != state.crop { needsLayout = true }
        }
        if needsLayout { layoutPages() }
    }

    private func applyConfigurationVisuals() {
        let background: UIColor = configuration.darkBackground ? .black : .systemBackground
        view.backgroundColor = background
        scrollView.backgroundColor = background
        spinner.color = configuration.darkBackground ? .white : .gray
        if textView != nil { updateTextAppearance() }
        for state in pageStates where !state.isText {
            state.surface.apply(configuration.colorAdjustment)
        }
    }

    // MARK: Pages

    private func buildPages() {
        let isTextSlot: Bool = {
            guard !slot.isSpread, document.pages.indices.contains(slot.primaryPageIndex) else { return false }
            if case .text = document.pages[slot.primaryPageIndex].content { return true }
            return false
        }()

        if isTextSlot {
            scrollView.isHidden = true
            pageStates = [PageState(pageIndex: slot.primaryPageIndex, isText: true)]
            installTextView()
            return
        }

        let pair = slot.visualPair(direction: configuration.direction)
        let visual: [Int] = [pair.left, pair.right].compactMap { $0 }
        for pageIndex in visual {
            let state = PageState(pageIndex: pageIndex, isText: false)
            if let cached = document.cachedBestPageImage(at: pageIndex) {
                state.image = cached
                if configuration.marginCropEnabled, let crop = cachedCrop(for: state, image: cached) {
                    state.crop = crop
                }
                state.isHiRes = cached.size.width > EPUBDocument.defaultPageMaxPixelDimension
                state.surface.setImage(cached, normalizedCrop: state.crop)
            }
            state.surface.apply(configuration.colorAdjustment)
            contentView.addSubview(state.surface)
            pageStates.append(state)
        }
        if configuration.marginCropEnabled {
            pageStates.forEach(requestCropIfNeeded(for:))
        }
    }

    private func cropKey(for state: PageState) -> String {
        "\(document.url.lastPathComponent)-\(state.pageIndex)"
    }

    private func cachedCrop(for state: PageState, image: UIImage? = nil) -> CGRect? {
        if let rect = ImageProcessor.cachedNormalizedContentRect(forKey: cropKey(for: state)) { return rect }
        if let image = image ?? state.image { return ImageProcessor.cachedNormalizedContentRect(for: image) }
        return nil
    }

    private func requestCropIfNeeded(for state: PageState) {
        guard configuration.marginCropEnabled, !state.cropRequested, let image = state.image else { return }
        if cachedCrop(for: state, image: image) != nil { return }
        state.cropRequested = true
        let key = cropKey(for: state)
        Task.detached(priority: .userInitiated) { [weak self] in
            let rect = ImageProcessor.detectNormalizedContentRect(in: image, cacheKey: key)
            await MainActor.run { [weak self] in
                guard let self else { return }
                state.cropRequested = false
                guard self.configuration.marginCropEnabled, state.crop != rect else { return }
                state.crop = rect
                state.surface.setNormalizedCrop(rect)
                self.layoutPages()
            }
        }
    }

    private func aspect(of state: PageState) -> CGFloat {
        if let image = state.image, image.size.width > 0, image.size.height > 0 {
            let w = image.size.width * state.crop.width
            let h = image.size.height * state.crop.height
            if w > 0, h > 0 { return w / h }
        }
        if let known = document.pageAspectRatio(at: state.pageIndex), known > 0.05 { return known }
        return 0.7
    }

    /// Lays out the zoomable container (aspect-fit) and the one or two page surfaces inside it.
    private func layoutPages() {
        guard isViewLoaded, !pageStates.contains(where: \.isText) else { return }
        let bounds = view.bounds.size
        guard bounds.width > 0, bounds.height > 0, !pageStates.isEmpty else { return }

        if scrollView.zoomScale != 1 { scrollView.setZoomScale(1, animated: false) }
        let ratios = pageStates.map(aspect(of:))
        let total = max(ratios.reduce(0, +), 0.05)
        var height = bounds.height
        var width = height * total
        if width > bounds.width {
            width = bounds.width
            height = width / total
        }
        width = floor(width * 2) / 2
        height = floor(height * 2) / 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentView.transform = .identity
        contentView.frame = CGRect(x: 0, y: 0, width: width, height: height)
        scrollView.contentSize = CGSize(width: width, height: height)
        var x: CGFloat = 0
        for (index, state) in pageStates.enumerated() {
            let pageWidth = index == pageStates.count - 1 ? width - x : (width * ratios[index] / total).rounded()
            state.surface.frame = CGRect(x: x, y: 0, width: pageWidth, height: height)
            x += pageWidth
        }
        if pageStates.count == 2 {
            let gutterWidth = max(8, width * 0.016)
            gutterLayer.frame = CGRect(x: pageStates[0].surface.frame.maxX - gutterWidth / 2, y: 0, width: gutterWidth, height: height)
        }
        CATransaction.commit()
        centerContent()
    }

    private func centerContent() {
        let content = scrollView.contentSize
        let bounds = scrollView.bounds.size
        let insetX = max(0, (bounds.width - content.width) / 2)
        let insetY = max(0, (bounds.height - content.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        if scrollView.zoomScale <= 1.001 {
            scrollView.contentOffset = CGPoint(x: -insetX, y: -insetY)
        }
    }

    private func refreshPlaceholders() {
        let missing = pageStates.contains { !$0.isText && $0.image == nil }
        if missing { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    // MARK: Loading

    /// Starts (or promotes) decoding of the slot's pages. Neighbouring, not-yet-visible slots load at utility
    /// priority; the visible slot is promoted to user-initiated and joins any in-flight decode.
    func startLoading(foreground: Bool) {
        for state in pageStates where !state.isText && state.image == nil {
            if let existing = loadTasks[state.pageIndex] {
                if existing.foreground || !foreground { continue }
                existing.task.cancel()
            }
            let pageIndex = state.pageIndex
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                let maxPixel = EPUBDocument.defaultPageMaxPixelDimension
                var image = await self.document.loadPageImage(at: pageIndex, maxPixelDimension: maxPixel, isForeground: foreground)
                if image == nil, !Task.isCancelled, self.isVisible {
                    image = await self.document.loadPageImage(at: pageIndex, maxPixelDimension: maxPixel, isForeground: true)
                }
                guard !Task.isCancelled, let image else { return }
                self.didLoad(image, pageIndex: pageIndex)
            }
            loadTasks[pageIndex] = (task, foreground)
        }
    }

    func cancelLoading() {
        loadTasks.values.forEach { $0.task.cancel() }
        loadTasks.removeAll()
        hiResTask?.cancel()
        hiResTask = nil
    }

    private func didLoad(_ image: UIImage, pageIndex: Int) {
        loadTasks[pageIndex] = nil
        guard let state = pageStates.first(where: { $0.pageIndex == pageIndex }) else { return }
        let before = aspect(of: state)
        state.image = image
        if configuration.marginCropEnabled, let crop = cachedCrop(for: state, image: image) {
            state.crop = crop
        }
        state.surface.setImage(image, normalizedCrop: state.crop)
        requestCropIfNeeded(for: state)
        if abs(aspect(of: state) - before) > 0.002 || lastLayoutSize == .zero {
            layoutPages()
        } else if state.surface.frame.isEmpty {
            layoutPages()
        }
        refreshPlaceholders()
    }

    /// Swaps in a higher-resolution decode once the user has zoomed in, so text stays crisp at 3-4x.
    private func loadHiResIfNeeded() {
        guard hiResTask == nil else { return }
        let base = EPUBDocument.defaultPageMaxPixelDimension
        let target = min(4096, base * 1.7)
        guard target > base + 64 else { return }
        let pending = pageStates.filter { !$0.isText && !$0.isHiRes && $0.image != nil }
        guard !pending.isEmpty else { return }
        hiResTask = Task { @MainActor [weak self] in
            for state in pending {
                guard let self, !Task.isCancelled else { return }
                let image = await self.document.loadPageImage(at: state.pageIndex, maxPixelDimension: target, isForeground: true)
                guard !Task.isCancelled, let image else { continue }
                state.isHiRes = true
                if let current = state.image?.cgImage, let new = image.cgImage, new.width > current.width {
                    state.image = image
                    state.surface.setImage(image, normalizedCrop: state.crop)
                }
            }
            self?.hiResTask = nil
        }
    }

    // MARK: Text pages

    private func installTextView() {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = false
        tv.alwaysBounceVertical = true
        tv.contentInsetAdjustmentBehavior = .never
        tv.backgroundColor = .clear
        tv.textContainer.lineFragmentPadding = 0
        tv.showsHorizontalScrollIndicator = false
        view.addSubview(tv)
        textView = tv
        updateTextAppearance()
    }

    private func updateTextInsets() {
        guard let tv = textView else { return }
        let maxWidth: CGFloat = 700
        let pad: CGFloat = 24
        let side = max(pad, (tv.bounds.width - maxWidth) / 2 + pad)
        tv.textContainerInset = UIEdgeInsets(top: pad + 24, left: side, bottom: pad + 40, right: side)
    }

    private func updateTextAppearance() {
        guard let tv = textView, document.pages.indices.contains(slot.primaryPageIndex),
              case .text(let title, let body) = document.pages[slot.primaryPageIndex].content else { return }
        let dark = configuration.darkBackground
        let warmth = configuration.colorAdjustment.warmth
        let background: UIColor
        if dark {
            background = UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1)
        } else if warmth > 0.15 {
            background = UIColor(red: 0.96, green: 0.92, blue: 0.84, alpha: 1)
        } else {
            background = UIColor(red: 0.98, green: 0.98, blue: 0.97, alpha: 1)
        }
        let foreground = dark ? UIColor(white: 0.90, alpha: 1) : UIColor(red: 0.14, green: 0.12, blue: 0.10, alpha: 1)
        view.backgroundColor = background
        tv.backgroundColor = background

        func serif(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            if let descriptor = base.fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: descriptor, size: size)
            }
            return base
        }
        let attributed = NSMutableAttributedString()
        if let title, !title.isEmpty {
            let titleStyle = NSMutableParagraphStyle()
            titleStyle.paragraphSpacing = 16
            attributed.append(NSAttributedString(string: title + "\n", attributes: [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: foreground,
                .paragraphStyle: titleStyle
            ]))
        }
        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.lineSpacing = 10
        attributed.append(NSAttributedString(string: body, attributes: [
            .font: serif(18, .regular),
            .foregroundColor: foreground,
            .paragraphStyle: bodyStyle
        ]))
        if tv.attributedText.string != attributed.string || tv.attributedText.length == 0 {
            tv.attributedText = attributed
        } else {
            tv.textColor = foreground
        }
    }

    // MARK: Gestures

    private func installGestures() {
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        view.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = self
        view.addGestureRecognizer(singleTap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.32
        longPress.delegate = self
        view.addGestureRecognizer(longPress)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        false
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        if textView != nil {
            onTapAction?(.toggleHUD)
            return
        }
        guard configuration.tapZonesEnabled else {
            onTapAction?(.toggleHUD)
            return
        }
        let location = gesture.location(in: view)
        let width = max(view.bounds.width, 1)
        let height = max(view.bounds.height, 1)
        let action = configuration.interactionMode.tapAction(
            normalizedX: Double(location.x / width),
            normalizedY: Double(location.y / height),
            direction: configuration.direction
        )
        onTapAction?(action)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard textView == nil else { return }
        if scrollView.zoomScale > 1.05 {
            scrollView.setZoomScale(1, animated: true)
        } else {
            let point = gesture.location(in: contentView)
            let zoom: CGFloat = 2.4
            let w = scrollView.bounds.width / zoom
            let h = scrollView.bounds.height / zoom
            scrollView.zoom(to: CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h), animated: true)
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard textView == nil else { return }
        switch gesture.state {
        case .began:
            loupeSnapshot = makeSnapshot()
            fallthrough
        case .changed:
            onLongPressChanged?(gesture.location(in: view), view.bounds.size, loupeSnapshot)
        case .ended, .cancelled, .failed:
            loupeSnapshot = nil
            onLongPressEnded?()
        default:
            break
        }
    }

    /// What the reader currently shows for this slot (crop + colour overlays included), for the loupe.
    func makeSnapshot() -> UIImage? {
        guard contentView.bounds.width > 0, contentView.bounds.height > 0 else { return pageStates.first?.image }
        let format = UIGraphicsImageRendererFormat.preferred()
        let renderer = UIGraphicsImageRenderer(bounds: contentView.bounds, format: format)
        return renderer.image { _ in
            contentView.drawHierarchy(in: contentView.bounds, afterScreenUpdates: false)
        }
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        textView == nil ? contentView : nil
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        reportZoomIfNeeded(force: false)
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        reportZoomIfNeeded(force: false)
        if scale > 1.35 { loadHiResIfNeeded() }
    }

    private func reportZoomIfNeeded(force: Bool) {
        let zoomed = scrollView.zoomScale > 1.02
        guard force || zoomed != isZoomedReported else { return }
        guard isVisible || force || !zoomed else { return }
        isZoomedReported = zoomed
        onZoomStateChanged?(slotIndex, zoomed)
    }
}

/// Composites two manga pages side-by-side into a crisp two-page spread with a subtle central spine gutter shadow.
enum SpreadImageComposer {
    static func compose(
        left: UIImage?,
        right: UIImage?,
        darkBackground: Bool,
        expectedDoublePage: Bool = false
    ) -> UIImage? {
        switch (left, right) {
        case (let l?, nil):
            guard expectedDoublePage else { return l }
            return renderHalfSpread(image: l, isLeftSide: true, darkBackground: darkBackground)
        case (nil, let r?):
            guard expectedDoublePage else { return r }
            return renderHalfSpread(image: r, isLeftSide: false, darkBackground: darkBackground)
        case (nil, nil):
            return nil
        case (let l?, let r?):
            let targetHeight = max(l.size.height, r.size.height)
            let lWidth = l.size.width * (targetHeight / max(l.size.height, 1))
            let rWidth = r.size.width * (targetHeight / max(r.size.height, 1))
            let totalSize = CGSize(width: lWidth + rWidth, height: targetHeight)

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            let renderer = UIGraphicsImageRenderer(size: totalSize, format: format)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                (darkBackground ? UIColor.black : UIColor.white).setFill()
                cg.fill(CGRect(origin: .zero, size: totalSize))

                l.draw(in: CGRect(x: 0, y: 0, width: lWidth, height: targetHeight))
                r.draw(in: CGRect(x: lWidth, y: 0, width: rWidth, height: targetHeight))

                // Subtle book center gutter crease (紙のノド影)
                let gutterWidth = max(14, totalSize.width * 0.016)
                let gutterRect = CGRect(x: lWidth - gutterWidth / 2, y: 0, width: gutterWidth, height: targetHeight)
                let colors = [
                    UIColor.clear.cgColor,
                    UIColor.black.withAlphaComponent(0.24).cgColor,
                    UIColor.clear.cgColor
                ] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.5, 1]) {
                    cg.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: gutterRect.minX, y: 0),
                        end: CGPoint(x: gutterRect.maxX, y: 0),
                        options: []
                    )
                }
            }
        }
    }

    private static func renderHalfSpread(image: UIImage, isLeftSide: Bool, darkBackground: Bool) -> UIImage {
        let pageW = max(image.size.width, 1)
        let pageH = max(image.size.height, 1)
        let totalSize = CGSize(width: pageW * 2, height: pageH)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: totalSize, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            (darkBackground ? UIColor.black : UIColor.white).setFill()
            cg.fill(CGRect(origin: .zero, size: totalSize))
            let drawX: CGFloat = isLeftSide ? 0 : pageW
            image.draw(in: CGRect(x: drawX, y: 0, width: pageW, height: pageH))
        }
    }
}

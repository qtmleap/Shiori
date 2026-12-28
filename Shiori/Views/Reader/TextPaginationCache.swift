import CryptoKit
import ShioriCore
import UIKit

/// Everything that decides the page breaks of one chapter.
struct TextPaginationKey: Hashable, Sendable {
    private let pageIndex: Int
    private let title: String?
    /// Stands in for the chapter text, which is too long to hash and retain per lookup.
    private let body: SHA256Digest
    private let rubyAnnotations: [EPUBRubyAnnotation]
    private let style: TextReadingStyle
    private let metrics: TextPageMetrics

    init(_ request: TextPaginationRequest) {
        pageIndex = request.pageIndex
        title = request.title
        body = Self.digest(request.body)
        rubyAnnotations = request.rubyAnnotations
        style = request.style
        metrics = request.metrics
    }

    /// Hardware-accelerated, so it stays fast for a 100,000-character chapter even in unoptimized builds.
    private static func digest(_ body: String) -> SHA256Digest {
        var hasher = SHA256()
        var text = body
        text.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        return hasher.finalize()
    }
}

/// Bounded least-recently-used cache of paginated chapters, shared by every page of one open book.
///
/// `paginate` runs off the main thread and lets concurrent callers share one job. The job is cancelled only once
/// every caller has given up.
@MainActor
final class TextPaginationCache {
    @MainActor
    private final class Job {
        let task: Task<TextChapterPaginationResult?, Never>
        var waiters: Set<UUID> = []

        init(task: Task<TextChapterPaginationResult?, Never>) {
            self.task = task
        }
    }

    /// Removes the observer with the cache; a main-actor `deinit` cannot touch isolated state.
    private final class NotificationToken {
        private let token: any NSObjectProtocol

        init(_ name: Notification.Name, handler: @escaping @Sendable (Notification) -> Void) {
            token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: handler)
        }

        deinit {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private let capacity: Int
    private var layouts: [TextPaginationKey: TextChapterLayout] = [:]
    /// Least recently used first.
    private var order: [TextPaginationKey] = []
    private var inFlight: [TextPaginationKey: Job] = [:]
    private var memoryWarning: NotificationToken?

    init(capacity: Int = 8) {
        self.capacity = max(capacity, 1)
        // The page on screen keeps its own layout, so everything here can be rebuilt.
        memoryWarning = NotificationToken(UIApplication.didReceiveMemoryWarningNotification) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeAll() }
        }
    }

    var count: Int {
        layouts.count
    }

    /// Synchronous pagination for tests; the reader uses `paginate`. Inset changes that leave the text area alone
    /// (HUD toggles) return the same instance.
    func layout( // swiftlint:disable:this function_parameter_count
        pageIndex: Int,
        title: String?,
        body: String,
        style: TextReadingStyle,
        viewportSize: CGSize,
        safeAreaInsets: UIEdgeInsets,
    ) -> TextChapterLayout {
        let metrics = TextPageMetrics.make(viewportSize: viewportSize, safeAreaInsets: safeAreaInsets, style: style)
        let request = TextPaginationRequest(
            pageIndex: pageIndex, title: title, body: body, style: style, metrics: metrics,
        )
        let key = TextPaginationKey(request)
        if let cached = cachedLayout(for: key) {
            return cached
        }
        let layout = TextPaginator.paginate(title: title, body: body, style: style, metrics: metrics)
        insert(layout, for: key)
        return layout
    }

    func cachedLayout(for key: TextPaginationKey) -> TextChapterLayout? {
        guard let cached = layouts[key] else { return nil }
        if let position = order.firstIndex(of: key) {
            order.remove(at: position)
        }
        order.append(key)
        return cached
    }

    /// `nil` when the calling task was cancelled. Pass `key` when it is already known, to skip hashing again.
    func paginate(
        _ request: TextPaginationRequest,
        key: TextPaginationKey? = nil,
        priority: TaskPriority = .userInitiated,
    ) async -> TextChapterLayout? {
        let key = key ?? TextPaginationKey(request)
        if Task.isCancelled {
            return nil
        }
        if let cached = cachedLayout(for: key) {
            return cached
        }
        let waiter = UUID()
        let job = inFlight[key] ?? Job(task: Task.detached(priority: priority) {
            try? TextPaginator.computePagination(request)
        })
        inFlight[key] = job
        job.waiters.insert(waiter)
        let result = await withTaskCancellationHandler {
            await job.task.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.release(waiter, of: job, for: key) }
        }
        release(waiter, of: job, for: key)
        guard !Task.isCancelled, let result else { return nil }
        // Another waiter of the same job may have stored it already.
        if let cached = cachedLayout(for: key) {
            return cached
        }
        let layout = TextChapterLayout(result: result)
        insert(layout, for: key)
        return layout
    }

    /// Idempotent: the cancellation handler and the normal exit both release the same waiter.
    private func release(_ waiter: UUID, of job: Job, for key: TextPaginationKey) {
        job.waiters.remove(waiter)
        guard job.waiters.isEmpty, inFlight[key] === job else { return }
        job.task.cancel()
        inFlight[key] = nil
    }

    private func insert(_ layout: TextChapterLayout, for key: TextPaginationKey) {
        layouts[key] = layout
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > capacity {
            layouts[order.removeFirst()] = nil
        }
    }

    func removeAll() {
        layouts.removeAll()
        order.removeAll()
    }
}

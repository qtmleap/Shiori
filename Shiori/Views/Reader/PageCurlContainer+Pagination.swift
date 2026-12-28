import ShioriCore
import UIKit

/// Page count of a text slot. Image slots have no state (always one page); a pending text slot is never one page.
enum SlotPaginationState {
    case pending(requestToken: UUID)
    case ready(TextChapterLayout)
}

/// Owns the running pagination tasks so that they are cancelled with their coordinator.
final class PaginationTaskBag {
    private var tasks: [UUID: Task<Void, Never>] = [:]

    deinit {
        tasks.values.forEach { $0.cancel() }
    }

    func insert(_ task: Task<Void, Never>, for token: UUID) {
        tasks[token] = task
    }

    func remove(_ token: UUID) {
        tasks[token] = nil
    }

    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
    }
}

extension PageCurlContainer.Coordinator {
    private static let maxReadyLayouts = 8

    /// What a finished pagination is checked against.
    private struct Ticket {
        let slot: Int
        let requestToken: UUID
        let navigationToken: Int
        let textGeneration: Int
        let slotsRevision: Int
        let documentID: ObjectIdentifier
        weak var target: ReaderSlotViewController?
    }

    // MARK: Lookup

    func isTextSlot(_ index: Int) -> Bool {
        parent.slots.indices.contains(index) && document.textChapter(in: parent.slots[index]) != nil
    }

    /// `true` while the page count of a text slot is unknown.
    func isPaginationPending(_ index: Int) -> Bool {
        isTextSlot(index) && textLayout(forSlot: index) == nil
    }

    /// Layout of a text slot when it is already known; never paginates. `nil` for image slots.
    func textLayout(forSlot index: Int) -> TextChapterLayout? {
        switch slotPaginationStates[index] {
            case let .ready(layout):
                return layout
            case .pending:
                return nil
            case nil:
                guard let request = paginationRequest(forSlot: index),
                      let cached = textPagination.cachedLayout(for: TextPaginationKey(request)) else { return nil }
                setReady(cached, forSlot: index)
                return cached
        }
    }

    private func paginationRequest(forSlot index: Int) -> TextPaginationRequest? {
        guard parent.slots.indices.contains(index), let chapter = document.textChapter(in: parent.slots[index]) else {
            return nil
        }
        return TextPaginationRequest(
            pageIndex: parent.slots[index].primaryPageIndex,
            title: chapter.title,
            body: chapter.body,
            rubyAnnotations: chapter.rubyAnnotations,
            style: parent.textStyle,
            metrics: TextPageMetrics.make(
                viewportSize: viewportSize, safeAreaInsets: viewportInsets, style: parent.textStyle,
                options: parent.textLayoutOptions,
            ),
        )
    }

    private func setReady(_ layout: TextChapterLayout, forSlot index: Int) {
        if slotPaginationStates.count >= Self.maxReadyLayouts {
            // Far chapters come back from the pagination cache.
            for (slot, state) in slotPaginationStates where abs(slot - displayedSlotIndex) > 2 {
                if case .ready = state {
                    slotPaginationStates[slot] = nil
                }
            }
        }
        slotPaginationStates[index] = .ready(layout)
    }

    // MARK: Requests

    /// Paginates the chapter on screen if its page count is still unknown.
    func ensureDisplayedPagination() {
        requestPagination(forSlot: displayedSlotIndex, priority: .userInitiated, target: cache[displayedPage])
    }

    /// Starts paginating a text slot off the main thread. A second request for the slot on screen supersedes the first
    /// (it raises the priority of the shared job); background requests never do.
    func requestPagination(
        forSlot index: Int, priority: TaskPriority, target: ReaderSlotViewController? = nil,
    ) {
        guard textLayout(forSlot: index) == nil, priority != .utility || slotPaginationStates[index] == nil,
              let request = paginationRequest(forSlot: index) else { return }
        let ticket = Ticket(
            slot: index,
            requestToken: UUID(),
            navigationToken: navigationToken,
            textGeneration: textGeneration,
            slotsRevision: lastSlotsRevision,
            documentID: ObjectIdentifier(document),
            target: target,
        )
        slotPaginationStates[index] = .pending(requestToken: ticket.requestToken)
        let pagination = textPagination
        let task = Task(priority: priority) { @MainActor [weak self] in
            let layout = await pagination.paginate(request, priority: priority)
            self?.paginationDidFinish(layout, ticket: ticket)
        }
        paginationTasks.insert(task, for: ticket.requestToken)
    }

    private func paginationDidFinish(_ layout: TextChapterLayout?, ticket: Ticket) {
        paginationTasks.remove(ticket.requestToken)
        guard case let .pending(token) = slotPaginationStates[ticket.slot], token == ticket.requestToken,
              ticket.textGeneration == textGeneration, ticket.slotsRevision == lastSlotsRevision,
              ticket.documentID == ObjectIdentifier(document) else { return }
        guard let layout else {
            slotPaginationStates[ticket.slot] = nil
            return
        }
        setReady(layout, forSlot: ticket.slot)
        if ticket.slot == displayedSlotIndex {
            // The controller asked for is only trusted while nothing has navigated since.
            showResolvedChapter(layout, target: ticket.navigationToken == navigationToken ? ticket.target : nil)
        } else {
            dropPlaceholders(ofSlot: ticket.slot)
            setNeedsNeighbourReload()
            setNeedsWarmUp()
        }
        onTextLayoutReady?()
    }

    // MARK: Resolution

    /// The chapter on screen got its page count: shows the intended page and replays what waited for it.
    private func showResolvedChapter(_ layout: TextChapterLayout, target: ReaderSlotViewController?) {
        let slot = displayedSlotIndex
        let progress = pendingJumpProgress.removeValue(forKey: slot)
        let anchorsAtEnd = pendingAnchorAtEndSlots.remove(slot) != nil
        let subPage = if let progress {
            layout.pageIndex(forProgress: progress)
        } else if anchorsAtEnd {
            layout.pageCount - 1
        } else {
            restoredPage(inSlot: slot).subPageIndex
        }
        let onScreen = [
            target, cache[displayedPage], pageViewController?.viewControllers?.first as? ReaderSlotViewController,
        ].compactMap(\.self).first { $0.slotIndex == slot }
        // Re-keyed: the placeholder (or the page of the old layout) was stored under another address.
        for (page, controller) in cache where controller === onScreen || page.slotIndex == slot {
            removeFromCache(page)
        }
        displayedPage = ReaderPageAddress(slotIndex: slot, subPageIndex: subPage)
        if let onScreen {
            onScreen.showTextPage(subPage, of: layout, generation: textGeneration)
            store(onScreen)
        } else {
            showDisplayedPage(direction: .forward, animated: false)
        }
        if pendingRecordSlots.remove(slot) != nil {
            recordProgress(at: displayedPage, progress: progress)
            parent.onTextPageTurned?()
        }
        refreshDisplayedEndState()
        if isTransitioning {
            // `finishTransition` plays the queued steps and reloads the neighbours.
            neighbourReloadPending = true
        } else {
            setNeedsNeighbourReload()
            if !playQueuedSteps() {
                setNeedsWarmUp()
            }
        }
    }

    /// Placeholders built for a neighbour are rebuilt with their real page.
    private func dropPlaceholders(ofSlot index: Int) {
        for (page, controller) in cache where page.slotIndex == index && controller.textLayout == nil {
            removeFromCache(page)
        }
    }

    // MARK: Invalidation

    /// Page breaks no longer apply. Intents (queued steps, jump target) survive a reflow.
    func resetPagination() {
        paginationTasks.cancelAll()
        slotPaginationStates.removeAll()
    }

    /// The book or the slot list changed, or another navigation replaced whatever was waiting.
    func clearPendingIntents() {
        pendingJumpProgress.removeAll()
        pendingAnchorAtEndSlots.removeAll()
        pendingRecordSlots.removeAll()
    }
}

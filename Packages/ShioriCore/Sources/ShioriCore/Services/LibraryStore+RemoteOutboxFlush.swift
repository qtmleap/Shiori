import Foundation

/// The flush currently running, and the login it runs for.
struct ActiveOutboxFlush {
    let sessionKey: JellyfinSyncSessionKey
    let recency: OutboxRecencyPolicy
    let task: Task<RemoteOutboxFlushResult, Never>
}

/// Whether progress edits are checked against the server's state before they are sent. Shared by reference, so a caller
/// that joins a running flush can still make it stricter; read right before each send.
@MainActor
final class OutboxRecencyPolicy {
    var checkServerRecency: Bool

    init(checkServerRecency: Bool) {
        self.checkServerRecency = checkServerRecency
    }
}

private enum PushOutcome: Equatable {
    case succeeded
    /// A newer edit replaced this one, or it was already sent; nothing to do.
    case superseded
    /// Stays queued without blocking others (hidden row, or no longer owned by this account).
    case skipped
    /// The server no longer knows the item, or the book was deleted.
    case dropped
    /// The server had newer progress, which was adopted instead.
    case resolvedFromServer
    /// The server has newer activity but no usable position. Stays queued: neither side may overwrite the other.
    case unresolvedConflict
    /// The server refuses this very edit; sending it again cannot help. Does not affect other edits.
    case rejectedPermanent(String)
    case cancelled
    case persistenceFailed
    case abortAuth
    case abortTransient
}

extension LibraryStore {
    private static let outboxBackoffDelays: [TimeInterval] = [5, 15, 45, 120]

    // MARK: - Scheduling

    /// Position updates are sent at most once per `JellyfinClient.progressSyncInterval` and book; everything else now.
    /// Rows the current login may not push stay queued.
    func schedulePush(_ mutation: PendingRemoteMutation) {
        guard hasHydratedOutbox, !persistenceLoadFailed, let sessionKey = currentJellyfinSyncKey(),
              let book = catalog.peek(id: mutation.key.bookId),
              Self.jellyfinPushItemId(for: book, session: sessionKey.session) == mutation.jellyfinItemId
        else { return }
        let key = mutation.key
        if mutation.progressAction == .updatePosition {
            let elapsed = Date().timeIntervalSince(lastProgressPushAt[key] ?? .distantPast)
            guard elapsed >= JellyfinClient.progressSyncInterval else {
                schedulePushAfterDelay(key, delay: JellyfinClient.progressSyncInterval - max(0, elapsed))
                return
            }
            lastProgressPushAt[key] = Date()
        }
        progressPushDelayTasks.removeValue(forKey: key)?.cancel()
        Task { @MainActor [weak self] in
            let recency = OutboxRecencyPolicy(checkServerRecency: false)
            guard await self?.send(mutation, sessionKey: sessionKey, recency: recency) == .abortTransient else { return }
            self?.scheduleOutboxBackoff()
        }
    }

    private func schedulePushAfterDelay(_ key: PendingRemoteMutationKey, delay: TimeInterval) {
        guard progressPushDelayTasks[key] == nil else { return }
        progressPushDelayTasks[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            progressPushDelayTasks[key] = nil
            lastProgressPushAt[key] = nil
            if let latest = pendingRemoteMutations[key] { schedulePush(latest) }
        }
    }

    // MARK: - Flush

    /// Alias of `flushPendingRemoteMutations(checkServerRecency:)`.
    @discardableResult
    public func flushRemoteOutbox(checkServerRecency: Bool = true) async -> RemoteOutboxFlushResult {
        await flushPendingRemoteMutations(checkServerRecency: checkServerRecency)
    }

    /// Sends every unsent edit of the current account, oldest first, and stops at the first failure that would hit the
    /// remaining ones too. Concurrent calls share one flush, with the strictest `checkServerRecency` of them. Edits restored from disk or that failed before are always
    /// checked against the server's state first; `checkServerRecency` extends that to all progress edits.
    @discardableResult
    public func flushPendingRemoteMutations(checkServerRecency: Bool = true) async -> RemoteOutboxFlushResult {
        if !catalog.isLoaded { await waitUntilLoaded() }
        rebindToCurrentSession()
        while let active = activeOutboxFlush {
            if checkServerRecency, active.sessionKey == currentJellyfinSyncKey() { active.recency.checkServerRecency = true }
            let result = await active.task.value
            if active.sessionKey == currentJellyfinSyncKey() { return result }
        }
        guard canSendOutbox, let sessionKey = currentJellyfinSyncKey() else { return RemoteOutboxFlushResult() }
        let recency = OutboxRecencyPolicy(checkServerRecency: checkServerRecency)
        let task = Task { @MainActor [weak self] in
            guard let self else { return RemoteOutboxFlushResult() }
            let result = await runOutboxFlush(sessionKey: sessionKey, recency: recency)
            activeOutboxFlush = nil
            return result
        }
        activeOutboxFlush = ActiveOutboxFlush(sessionKey: sessionKey, recency: recency, task: task)
        return await task.value
    }

    /// Fire-and-forget flush, skipped when there is nothing to send or no login.
    func flushPendingRemoteMutationsInBackground() {
        guard !pendingRemoteMutations.isEmpty, canSendOutbox, currentJellyfinSyncKey() != nil else { return }
        Task { @MainActor [weak self] in
            _ = await self?.flushPendingRemoteMutations(checkServerRecency: true)
        }
    }

    /// Until the library is loaded, an unknown book cannot be told apart from a deleted one.
    private var canSendOutbox: Bool {
        guard let writer else { return false }
        return hasHydratedOutbox && catalog.isLoaded && !persistenceLoadFailed && !writer.isReadOnly
    }

    private func runOutboxFlush(
        sessionKey: JellyfinSyncSessionKey,
        recency: OutboxRecencyPolicy,
    ) async -> RemoteOutboxFlushResult {
        outboxBackoffTask?.cancel()
        outboxBackoffTask = nil
        var result = RemoteOutboxFlushResult()
        var attempted: [PendingRemoteMutationKey: Int64] = [:]
        // Repeats for edits made while earlier ones were being sent.
        while true {
            let batch = pendingMutations(ownedBy: sessionKey.session).filter { attempted[$0.key] != $0.generation }
            if batch.isEmpty { return result }
            for mutation in batch {
                attempted[mutation.key] = mutation.generation
                progressPushDelayTasks.removeValue(forKey: mutation.key)?.cancel()
                let outcome = await send(mutation, sessionKey: sessionKey, recency: recency)
                if outcome == .abortTransient { scheduleOutboxBackoff() }
                guard result.record(outcome) else { return result }
            }
        }
    }

    private func pendingMutations(ownedBy session: JellyfinServerSession) -> [PendingRemoteMutation] {
        let scope = JellyfinLibraryScope(session: session)
        return pendingRemoteMutations.values
            .filter { $0.key.serverId == scope.stableServerId && $0.key.userId == scope.stableUserId }
            .sorted { ($0.updatedAt, $0.id) < ($1.updatedAt, $1.id) }
    }

    // MARK: - Backoff

    private func scheduleOutboxBackoff() {
        guard outboxBackoffTask == nil, outboxBackoffAttempt < Self.outboxBackoffDelays.count else { return }
        let delay = Self.outboxBackoffDelays[outboxBackoffAttempt]
        outboxBackoffAttempt += 1
        outboxBackoffTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            outboxBackoffTask = nil
            await flushPendingRemoteMutations(checkServerRecency: true)
        }
    }

    func resetOutboxBackoff() {
        outboxBackoffAttempt = 0
        outboxBackoffTask?.cancel()
        outboxBackoffTask = nil
    }

    // MARK: - Sending One Mutation

    /// Queues the mutation behind every earlier request for the same account and item.
    private func send(
        _ mutation: PendingRemoteMutation,
        sessionKey: JellyfinSyncSessionKey,
        recency: OutboxRecencyPolicy,
    ) async -> PushOutcome {
        let key = mutation.key
        let tailKey = "\(key.serverId)\u{1F}\(key.userId)\u{1F}\(mutation.jellyfinItemId)"
        let outcome = try? await jellyfinClient.enqueueBookMutation(tailKey: tailKey) { [weak self] in
            await self?.execute(mutation, sessionKey: sessionKey, recency: recency)
        }
        return outcome ?? .cancelled
    }

    /// Durable first, then sent, then removed. Everything is re-checked after each suspension.
    private func execute(
        _ mutation: PendingRemoteMutation,
        sessionKey: JellyfinSyncSessionKey,
        recency: OutboxRecencyPolicy,
    ) async -> PushOutcome {
        if let obstacle = obstacle(to: mutation, sessionKey: sessionKey) { return obstacle }
        do {
            try await waitUntilDurable(mutation.key)
        } catch {
            return .persistenceFailed
        }
        if let obstacle = obstacle(to: mutation, sessionKey: sessionKey) { return obstacle }
        do {
            let mayBeOutdated = recency.checkServerRecency || requiresRecencyCheckKeys.contains(mutation.key)
            if mutation.key.field == .progress, mayBeOutdated {
                let remote = try await jellyfinClient.fetchUserData(itemId: mutation.jellyfinItemId, auth: sessionKey.auth)
                if let obstacle = obstacle(to: mutation, sessionKey: sessionKey) { return obstacle }
                switch adoptIfNewer(remote, than: mutation) {
                    case .adopted, .equivalent:
                        return .resolvedFromServer
                    case .unusable:
                        // A later flush without a recency check must not send it blindly either.
                        requiresRecencyCheckKeys.insert(mutation.key)
                        return .unresolvedConflict
                    case nil:
                        break
                }
            }
            try await push(mutation, auth: sessionKey.auth)
        } catch {
            return handleFailure(error, of: mutation, sessionKey: sessionKey)
        }
        if let stale = staleness(of: mutation, sessionKey: sessionKey) { return stale }
        removePendingMutation(mutation)
        resetOutboxBackoff()
        return .succeeded
    }

    /// Why an answer that has just arrived for `mutation` must not change the outbox (`nil` = it still applies). Edits of
    /// an account that was signed out meanwhile stay queued and are compared with the server before they are sent again.
    private func staleness(of mutation: PendingRemoteMutation, sessionKey: JellyfinSyncSessionKey) -> PushOutcome? {
        let isLatestEdit = pendingRemoteMutations[mutation.key]?.generation == mutation.generation
        guard currentJellyfinSyncKey() == sessionKey else {
            if isLatestEdit { requiresRecencyCheckKeys.insert(mutation.key) }
            return .cancelled
        }
        return isLatestEdit ? nil : .superseded
    }

    /// Why `mutation` must not be sent right now (`nil` = go ahead). Drops it when its book was deleted.
    private func obstacle(to mutation: PendingRemoteMutation, sessionKey: JellyfinSyncSessionKey) -> PushOutcome? {
        guard canSendOutbox, currentJellyfinSyncKey() == sessionKey else { return .cancelled }
        guard pendingRemoteMutations[mutation.key]?.generation == mutation.generation else { return .superseded }
        if rejectedMutations[mutation.key]?.generation == mutation.generation { return .skipped }
        guard let book = catalog.peek(id: mutation.key.bookId) else {
            // Edits of hidden books wait for their return, those of other accounts for their login.
            if isKnownOutsideCatalog(mutation.key.bookId) { return .skipped }
            removePendingMutation(mutation)
            return .dropped
        }
        let itemId = Self.jellyfinPushItemId(for: book, session: sessionKey.session)
        return itemId == mutation.jellyfinItemId ? nil : .skipped
    }

    private func isKnownOutsideCatalog(_ bookId: String) -> Bool {
        hiddenRemoteBooks[bookId] != nil || inactiveAccountRemoteBooks[bookId] != nil
            || ambiguousLegacyRemoteBooks[bookId] != nil
    }

    private func waitUntilDurable(_ key: PendingRemoteMutationKey) async throws {
        guard let writer, let sequence = pendingPersistenceSeq[key], sequence > writer.committedSequence else { return }
        try await writer.waitForCommit(upTo: sequence)
    }

    /// Replaces the local edit with the server's state when another device read the book later. `nil` when the edit is
    /// the newer one; on `.unusable` the edit is left as it is.
    private func adoptIfNewer(_ remote: JellyfinUserData, than mutation: PendingRemoteMutation) -> RemoteProgressAdoption? {
        var adoption = RemoteProgressAdoption.unusable
        let editDate = mutation.progressAction == .markUnplayed ? nil : mutation.lastReadDate
        guard let remoteDate = remote.parsedLastPlayedDate,
              remoteDate > (editDate ?? mutation.updatedAt).addingTimeInterval(1),
              let result = catalog.update(id: mutation.key.bookId, { book in
                  adoption = RemoteBookPatch.applyRemoteProgress(to: &book, userData: remote, lastPlayedDate: remoteDate)
              })
        else { return nil }
        guard adoption != .unusable else { return .unusable }
        let book = result.book
        catalog.publish(result.impact)
        readingState.existingState(for: book.id)?.apply(book)
        readingState.noteReadingActivity(
            bookId: book.id,
            isCompleted: book.isCompleted,
            hasLastRead: book.lastReadDate != nil,
        )
        removePendingMutation(mutation) { $0.upsertBook(book) }
        return adoption
    }

    private func push(_ mutation: PendingRemoteMutation, auth: JellyfinAuthenticatedContext) async throws {
        let itemId = mutation.jellyfinItemId
        guard mutation.key.field == .progress else {
            try await jellyfinClient.pushFavorite(itemId: itemId, isFavorite: mutation.favoriteValue ?? false, auth: auth)
            return
        }
        lastProgressPushAt[mutation.key] = Date()
        let action = mutation.progressAction ?? .updatePosition
        let ticks = action != .updatePosition ? 0 : ReadingProgressMath.jellyfinTicks(for: JellyfinTickEncodeInput(
            currentPage: mutation.currentPage ?? 0,
            totalPages: mutation.totalPages ?? 0,
            chapterProgress: mutation.chapterProgress ?? 0,
            isCompleted: mutation.isCompleted ?? false,
            fileExtension: mutation.fileExtension,
            runTimeTicks: mutation.runTimeTicks,
        ))
        try await jellyfinClient.pushReadingProgress(JellyfinProgressPushRequest(
            itemId: itemId,
            action: action,
            ticks: ticks,
            isCompleted: mutation.isCompleted ?? false,
            lastReadDate: mutation.lastReadDate,
        ), auth: auth)
    }

    private func handleFailure(
        _ error: Error,
        of mutation: PendingRemoteMutation,
        sessionKey: JellyfinSyncSessionKey,
    ) -> PushOutcome {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .cancelled }
        if error as? JellyfinSnapshotError == .sessionChanged { return .cancelled }
        let stale = staleness(of: mutation, sessionKey: sessionKey)
        if stale == .cancelled { return .cancelled }
        let outcome: PushOutcome
        switch error as? JellyfinError {
            case .httpError(statusCode: 404, _):
                if let stale { return stale }
                removePendingMutation(mutation)
                return .dropped
            // The client has marked the login as expired (see `JellyfinClient.isAuthenticationExpired`).
            case .httpError(statusCode: 401, _), .httpError(statusCode: 403, _), .notAuthenticated:
                outcome = .abortAuth
            case let .httpError(statusCode, _) where (400 ..< 500).contains(statusCode) && ![408, 429].contains(statusCode):
                if let stale { return stale }
                let message = error.localizedDescription
                rejectedMutations[mutation.key] = RejectedRemoteMutation(generation: mutation.generation, message: message)
                return .rejectedPermanent(message)
            default:
                outcome = .abortTransient
        }
        // By the time it is retried, another device may have moved on.
        if pendingRemoteMutations[mutation.key] != nil { requiresRecencyCheckKeys.insert(mutation.key) }
        return outcome
    }
}

extension RemoteOutboxFlushResult {
    /// Counts `outcome`; `false` when the flush has to stop.
    fileprivate mutating func record(_ outcome: PushOutcome) -> Bool {
        switch outcome {
            case .superseded, .skipped:
                return true
            case .cancelled:
                return false
            case .succeeded:
                succeeded += 1
            case .dropped:
                dropped += 1
            case .resolvedFromServer:
                resolvedFromServer += 1
            case .unresolvedConflict, .rejectedPermanent:
                failed += 1
            case .persistenceFailed, .abortAuth, .abortTransient:
                failed += 1
                attempted += 1
                return false
        }
        attempted += 1
        return true
    }
}

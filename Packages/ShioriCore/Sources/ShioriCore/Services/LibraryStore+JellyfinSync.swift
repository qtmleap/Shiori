import Foundation

/// Identity a sync is bound to; any change mid-flight aborts without mutating the library.
struct JellyfinSyncSessionKey: Equatable {
    let session: JellyfinServerSession
    let token: String
    /// Distinguishes two logins to the same account (A -> B -> A).
    let epoch: Int64

    var auth: JellyfinAuthenticatedContext {
        JellyfinAuthenticatedContext(session: session, token: token, epoch: epoch)
    }
}

extension LibraryStore {
    // MARK: - Jellyfin Sync (verified full reconciliation)

    /// Back-compat entry point used by the UI: runs a verified full reconciliation (see `reconcileJellyfinLibrary`).
    public func syncBooksFromJellyfin() async {
        _ = await reconcileJellyfinLibrary()
    }

    /// `reconcileJellyfinLibrary()` for callers that react to the outcome. A refused login ends as `.failed` and sets
    /// `JellyfinClient.isAuthenticationExpired`.
    @discardableResult
    public func syncJellyfinLibrary() async -> JellyfinSyncOutcome {
        await reconcileJellyfinLibrary()
    }

    /// Fetches a complete, verified snapshot of every Jellyfin Book and reconciles the local library against it:
    /// server metadata is rebuilt, new items are inserted, reappearing items are revived with their progress, and
    /// remote-only rows the server no longer lists are hidden (reversibly). Downloads, in-flight transfers, local
    /// imports, samples and other servers' rows are never hidden. Fetch failures, cancellation, session changes or an
    /// unloaded / unwritable store leave the library untouched; `.completed` and `.partialSyncFailure` are returned only
    /// after the changes were committed to disk (a failed commit returns `.failed` and keeps the changes queued for retry).
    ///
    /// Unsent local edits are pushed first. Those the server did not take turn the outcome into `.partialSyncFailure`, but
    /// the listing is applied nevertheless; edits of hidden books merely wait and do not count. Whatever is still unsent,
    /// or edited while the listing is being fetched, is fenced off from the fetched user data.
    @discardableResult
    public func reconcileJellyfinLibrary() async -> JellyfinSyncOutcome {
        guard let key = currentJellyfinSyncKey() else { return .notConnected }
        guard !catalog.isSyncingJellyfin else { return .alreadyRunning }
        rebindToCurrentSession()
        catalog.isSyncingJellyfin = true
        defer { catalog.isSyncingJellyfin = false }

        let isSessionCurrent: @MainActor () -> Bool = { [weak self] in self?.currentJellyfinSyncKey() == key }
        if !catalog.isLoaded {
            await waitUntilLoaded()
        }
        guard !persistenceLoadFailed, hasHydratedOutbox else {
            return finishJellyfinSync(.failed(Self.persistenceUnavailableMessage))
        }
        let outbound = await flushOutbox(checkServerRecency: true)
        if let stop = syncInterruption(isSessionCurrent) {
            return finishJellyfinSync(stop)
        }

        // Before the request: edits made, confirmed or answered with "not found" from here on may be newer than the listing.
        let fence = captureReconciliationFence(for: JellyfinLibraryScope(session: key.session))
        let remote: [JellyfinBaseItem]
        do {
            remote = try await jellyfinClient.fetchAllBooks()
        } catch {
            return finishJellyfinSync(Self.outcome(for: error))
        }
        let outcome = await runJellyfinReconciliation(remote: remote, fence: fence, isSessionCurrent: isSessionCurrent)
        guard case .completed = outcome else { return finishJellyfinSync(outcome) }
        // Some may have been sent, replaced or discarded since.
        let unsent = outbound.failures.filter { pendingRemoteMutations[$0.key] != nil }
        guard let first = unsent.first else { return finishJellyfinSync(outcome) }
        return finishJellyfinSync(.partialSyncFailure(failedOutboundCount: unsent.count, message: first.reason))
    }

    /// Reconciles against a caller-supplied snapshot. `remote` **must** be complete and verified (e.g. from
    /// `JellyfinClient.fetchAllBooks()`); an empty array hides every owned remote-only row.
    /// `isSessionCurrent` is re-checked after every suspension; returning `false` aborts with no mutation.
    ///
    /// Pass a `fence` captured *before* `remote` was requested (`captureReconciliationFence(for:)`) so edits made or
    /// confirmed during the fetch are kept; without one, only edits from this call on are. A fence of another scope, or
    /// a scope other than the signed-in account, aborts with `.sessionChanged`.
    @discardableResult
    public func applyJellyfinSnapshot(
        _ remote: [JellyfinBaseItem],
        scope: JellyfinLibraryScope,
        fence: ReconciliationFence? = nil,
        isSessionCurrent: @escaping @MainActor () -> Bool = { true },
    ) async -> JellyfinSyncOutcome {
        guard !catalog.isSyncingJellyfin else { return .alreadyRunning }
        catalog.isSyncingJellyfin = true
        defer { catalog.isSyncingJellyfin = false }
        let fence = fence ?? captureReconciliationFence(for: scope)
        rebindToCurrentSession()
        guard fence.scope == scope, boundScope?.isSameAccount(as: scope) ?? true else {
            return finishJellyfinSync(.sessionChanged)
        }
        return await finishJellyfinSync(
            runJellyfinReconciliation(remote: remote, fence: fence, isSessionCurrent: isSessionCurrent),
        )
    }

    /// Live lookup of a hidden (server-missing) Jellyfin row.
    public func hiddenRemoteBook(id: String) -> MangaItem? {
        hiddenRemoteBooks[id]
    }

    func currentJellyfinSyncKey() -> JellyfinSyncSessionKey? {
        guard let session = jellyfinClient.session, let token = jellyfinClient.accessToken, !token.isEmpty else {
            return nil
        }
        return JellyfinSyncSessionKey(session: session, token: token, epoch: jellyfinClient.sessionEpoch)
    }

    /// The caller reports the outcome (`finishJellyfinSync`).
    private func runJellyfinReconciliation(
        remote: [JellyfinBaseItem],
        fence: ReconciliationFence,
        isSessionCurrent: @escaping @MainActor () -> Bool,
    ) async -> JellyfinSyncOutcome {
        if let stop = syncInterruption(isSessionCurrent) {
            return stop
        }
        if !catalog.isLoaded {
            await waitUntilLoaded()
        }
        if let stop = syncInterruption(isSessionCurrent) {
            return stop
        }
        // Never reconcile against a library that failed to load (it would look empty), and never start destructive
        // changes while earlier writes cannot be committed.
        guard !persistenceLoadFailed, hasHydratedOutbox, let writer else {
            return .failed(Self.persistenceUnavailableMessage)
        }
        do {
            try await writer.flush()
        } catch {
            return .failed(error.localizedDescription)
        }
        if let stop = syncInterruption(isSessionCurrent) {
            return stop
        }

        let active = catalog.peekAll()
        let hidden = Array(hiddenRemoteBooks.values)
        let reservedIds = reservedBookIds
        let scope = fence.scope
        let legacyOwner = LibraryAccountPartition.legacyOwner(
            for: scope,
            among: allKnownBooks,
            recorded: legacyVerifiedOwners,
        )
        let plan = await Task.detached(priority: .utility) {
            LibrarySyncPlanner.reconcile(
                active: active,
                hidden: hidden,
                reservedIds: reservedIds,
                remote: remote,
                scope: scope,
                verifiedLegacyOwner: legacyOwner,
            )
        }.value
        if let stop = syncInterruption(isSessionCurrent) {
            return stop
        }

        // From here to the single persistence enqueue everything is synchronous on the main actor (atomic with
        // respect to cancellation and session changes).
        let (summary, shouldRetryPresent) = applyReconciliation(plan, fence: fence)
        // Success is only reported once the rows are committed. On failure the transaction was rolled back and the
        // batch stays queued (under any newer local edits) for the next drain, so disk and memory reconverge.
        do {
            try await writer.flush()
        } catch {
            return .failed(error.localizedDescription)
        }
        // Edits made while a row was hidden can be sent now, and so can those wrongly answered with "not found".
        if summary.restored > 0 || shouldRetryPresent {
            flushPendingRemoteMutationsInBackground()
        }
        return .completed(summary)
    }

    static var persistenceUnavailableMessage: String {
        ShioriL10n.text("ライブラリデータを読み込めませんでした")
    }

    private func syncInterruption(_ isSessionCurrent: @MainActor () -> Bool) -> JellyfinSyncOutcome? {
        if Task.isCancelled {
            return .cancelled
        }
        if !isSessionCurrent() {
            return .sessionChanged
        }
        return nil
    }

    // MARK: Apply (main actor, synchronous)

    /// `shouldRetryPresent`: the listing contains items whose unsent edits were answered with "not found".
    private func applyReconciliation(
        _ plan: JellyfinReconciliationPlan,
        fence: ReconciliationFence,
    ) -> (summary: JellyfinReconciliationSummary, shouldRetryPresent: Bool) {
        var summary = JellyfinReconciliationSummary()
        summary.remoteCount = plan.remoteCount
        summary.collisions = plan.collisions.count
        var persisted: [MangaItem] = []

        applyMetadataUpdates(plan, fence: fence, summary: &summary, persisted: &persisted)
        let hiddenIds = hideMissingRows(plan, scope: fence.scope, summary: &summary, persisted: &persisted)
        applyAdditions(plan, fence: fence, excluding: hiddenIds, summary: &summary, persisted: &persisted)

        readingState.rebuildContinueReading(from: catalog.peekAll())
        let notFound = resolveUnverifiedNotFoundMutations(
            presentRemoteItemIds: plan.presentRemoteItemIds,
            scope: fence.scope,
            eligibleGenerations: fence.eligibleNotFoundGenerations,
        )
        if !persisted.isEmpty || !notFound.droppedStorageKeys.isEmpty {
            writer?.enqueue { batch in
                persisted.forEach { batch.upsertBook($0) }
                notFound.droppedStorageKeys.forEach { batch.deletePendingMutation(storageKey: $0) }
            }
        }
        pruneSampleBooksIfRealLibraryExists()
        return (summary, notFound.hasConfirmedPresent)
    }

    /// Refreshes server metadata on the *live* rows (edits the snapshot may predate are preserved).
    private func applyMetadataUpdates(
        _ plan: JellyfinReconciliationPlan,
        fence: ReconciliationFence,
        summary: inout JellyfinReconciliationSummary,
        persisted: inout [MangaItem],
    ) {
        var impact: CatalogStore.ChangeImpact = .none
        for update in plan.updates {
            guard let live = catalog.peek(id: update.bookId),
                  fence.scope.mayAdopt(live, verifiedLegacyOwner: plan.verifiedLegacyOwner) else { continue }
            let protected = protectedFields(forBookId: update.bookId, fence: fence)
            var expected = live
            update.patch.apply(to: &expected, protectedFields: protected)
            let derived = expected.hasSameCatalogFields(as: update.plannedAfter) ? update.derived : nil
            guard let result = catalog.update(id: update.bookId, derived: derived, { $0 = expected }),
                  result.impact != .none else { continue }
            impact = max(impact, result.impact)
            persisted.append(result.book)
            readingState.existingState(for: result.book.id)?.apply(result.book)
            summary.updated += 1
        }
        catalog.publish(impact)
    }

    /// Hides owned remote-only rows the server no longer lists (protection re-checked live). Catalog-only removal:
    /// files, bookmarks, history and reading state are left untouched so they reattach on reappearance.
    private func hideMissingRows(
        _ plan: JellyfinReconciliationPlan,
        scope: JellyfinLibraryScope,
        summary: inout JellyfinReconciliationSummary,
        persisted: inout [MangaItem],
    ) -> Set<String> {
        let now = Date()
        var hiddenIds = Set<String>()
        for id in plan.hideCandidates {
            guard let live = catalog.peek(id: id),
                  scope.owns(live, verifiedLegacyOwner: plan.verifiedLegacyOwner) else { continue }
            if isProtectedFromHiding(live) {
                summary.keptLocal += 1
                continue
            }
            var row = live
            row.remoteMissingSince = now
            hiddenRemoteBooks[id] = row
            hiddenIds.insert(id)
            persisted.append(row)
        }
        guard !hiddenIds.isEmpty else { return hiddenIds }
        catalog.remove(ids: hiddenIds)
        if let lastActiveBookId, hiddenIds.contains(lastActiveBookId) {
            self.lastActiveBookId = nil
        }
        summary.hidden = hiddenIds.count
        return hiddenIds
    }

    /// Revives reappearing hidden rows (progress intact), then inserts brand-new ones.
    private func applyAdditions(
        _ plan: JellyfinReconciliationPlan,
        fence: ReconciliationFence,
        excluding hiddenIds: Set<String>,
        summary: inout JellyfinReconciliationSummary,
        persisted: inout [MangaItem],
    ) {
        var additions: [(book: MangaItem, derived: BookDerived?)] = []
        for restoration in plan.restorations {
            guard let live = hiddenRemoteBooks[restoration.bookId],
                  fence.scope.mayAdopt(live, verifiedLegacyOwner: plan.verifiedLegacyOwner),
                  !catalog.contains(id: restoration.bookId) else { continue }
            var row = live
            restoration.patch.apply(to: &row, protectedFields: protectedFields(forBookId: restoration.bookId, fence: fence))
            hiddenRemoteBooks.removeValue(forKey: restoration.bookId)
            additions.append((row, nil))
            persisted.append(row)
            summary.restored += 1
        }
        let reservedIds = reservedBookIds
        for insertion in plan.insertions {
            let id = insertion.book.id
            guard !catalog.contains(id: id), hiddenRemoteBooks[id] == nil, !hiddenIds.contains(id),
                  !reservedIds.contains(id) else { continue }
            additions.append((insertion.book, insertion.derived))
            persisted.append(insertion.book)
            summary.inserted += 1
        }
        guard !additions.isEmpty else { return }
        catalog.insert(additions, atFront: false)
        readingState.seed(additions.map(\.book))
    }

    /// Rows that stay visible even when the server no longer lists them.
    func isProtectedFromHiding(_ book: MangaItem) -> Bool {
        book.localFileName != nil
            || downloadManager.isTransferInFlight(bookId: book.id)
            || downloadManager.hasLocalFile(book)
    }

    // MARK: Hidden-row maintenance

    /// Applies a reading-state mutation to a hidden row (e.g. the reader kept a copy open while it was hidden) and
    /// persists it, so live reading changes are never lost. Returns the updated row, or `nil` if not hidden.
    @discardableResult
    func mutateHiddenRemoteBook(id: String, _ mutate: (inout MangaItem) -> Void) -> MangaItem? {
        guard var row = hiddenRemoteBooks[id] else { return nil }
        let before = row
        mutate(&row)
        row.remoteMissingSince = before.remoteMissingSince
        guard row != before else { return row }
        hiddenRemoteBooks[id] = row
        writer?.upsertBook(row)
        return row
    }

    /// Moves a hidden row back into the active catalog (e.g. it gained a local file). Returns `true` on success.
    @discardableResult
    func unhideRemoteBook(id: String) -> Bool {
        guard var row = hiddenRemoteBooks.removeValue(forKey: id) else { return false }
        guard !catalog.contains(id: id) else { return true }
        row.remoteMissingSince = nil
        catalog.insert([(row, nil)], atFront: false)
        readingState.seed([row])
        readingState.rebuildContinueReading(from: catalog.peekAll())
        writer?.upsertBook(row)
        flushPendingRemoteMutationsInBackground()
        return true
    }

    // MARK: Outcome

    private static func outcome(for error: Error) -> JellyfinSyncOutcome {
        if error is CancellationError || Task.isCancelled {
            return .cancelled
        }
        if let snapshotError = error as? JellyfinSnapshotError, snapshotError == .sessionChanged {
            return .sessionChanged
        }
        if case JellyfinError.notAuthenticated = error {
            return .notConnected
        }
        return .failed(error.localizedDescription)
    }

    private func finishJellyfinSync(_ outcome: JellyfinSyncOutcome) -> JellyfinSyncOutcome {
        lastJellyfinSyncOutcome = outcome
        switch outcome {
            case let .completed(summary):
                catalog.lastSyncFailed = false
                catalog.lastSyncMessage = ShioriL10n.text("\(summary.remoteCount) 冊を同期しました")
            case let .partialSyncFailure(count, message):
                // Fetching the library again would not help: the outbox repeats what is worth repeating.
                catalog.lastSyncFailed = false
                catalog.lastSyncMessage = ShioriL10n.text("一部の変更を同期できませんでした（\(count) 件）: \(message)")
            case .sessionChanged:
                catalog.lastSyncFailed = true
                let reason = JellyfinSnapshotError.sessionChanged.localizedDescription
                catalog.lastSyncMessage = ShioriL10n.text("同期エラー: \(reason)")
            case let .failed(message):
                catalog.lastSyncFailed = true
                catalog.lastSyncMessage = ShioriL10n.text("同期エラー: \(message)")
            case .cancelled, .alreadyRunning, .notConnected:
                break
        }
        return outcome
    }
}

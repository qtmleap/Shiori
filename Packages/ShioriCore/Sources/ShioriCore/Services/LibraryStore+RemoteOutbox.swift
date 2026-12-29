import Foundation

/// The Jellyfin account and item a book's user data belongs to.
public struct JellyfinOutboxTarget: Hashable, Sendable {
    public let serverId: String
    public let userId: String
    public let itemId: String
}

/// Marks the moment a server listing was requested. Any book field with an edit that was unsent at that moment, is
/// unsent now, or was edited / confirmed since, may be older in the listing than what the user sees.
public struct ReconciliationFence: Sendable {
    let scope: JellyfinLibraryScope
    let capturedSequence: Int64
    let initiallyPending: PendingMutationProtection
    /// Edits already answered with HTTP 404 at that moment. Only these can be discarded for missing in the listing.
    let eligibleNotFoundGenerations: [PendingRemoteMutationKey: Int64]
}

/// Local favorite / progress edits are stored together with a durable outbox row and leave the outbox only once the
/// server confirmed them (`LibraryStore+RemoteOutboxFlush.swift` does the sending).
extension LibraryStore {
    enum UserDataEdit {
        /// The book's current `isFavorite`.
        case favorite
        /// The book's current position / completion.
        case progress(JellyfinProgressSyncAction)
    }

    // MARK: - Queueing

    /// Where edits of `book` have to be sent, taken from the row itself so it also works signed out, offline and on
    /// hidden rows. `nil` for rows never verified against a server account.
    public nonisolated static func jellyfinOutboxTarget(for book: MangaItem) -> JellyfinOutboxTarget? {
        func nonEmpty(_ raw: String?) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
            return trimmed
        }
        guard book.source == .jellyfin,
              let serverId = nonEmpty(book.jellyfinServerId),
              let userId = nonEmpty(book.jellyfinUserId),
              let itemId = nonEmpty(book.jellyfinItemId)
        else { return nil }
        return JellyfinOutboxTarget(serverId: serverId, userId: userId, itemId: itemId)
    }

    /// Persists an already applied edit and its outbox row in one transaction, then schedules the push.
    func commitUserDataEdit(_ book: MangaItem, _ edit: UserDataEdit, history: ReadingHistoryEntry? = nil) {
        let mutation = Self.jellyfinOutboxTarget(for: book).map { registerMutation(for: book, target: $0, edit: edit) }
        let sequence = writer?.enqueue { batch in
            batch.upsertBook(book)
            if let history {
                batch.upsertHistory(history)
            }
            if let mutation {
                batch.upsertPendingMutation(mutation)
            }
        }
        guard let mutation, let sequence else { return }
        pendingPersistenceSeq[mutation.key] = sequence
        schedulePush(mutation)
    }

    private func registerMutation(
        for book: MangaItem,
        target: JellyfinOutboxTarget,
        edit: UserDataEdit,
    ) -> PendingRemoteMutation {
        let field: RemoteMutationField = if case .favorite = edit {
            .favorite
        } else {
            .progress
        }
        let key = PendingRemoteMutationKey(serverId: target.serverId, userId: target.userId, bookId: book.id, field: field)
        var mutation = PendingRemoteMutation(
            key: key,
            jellyfinItemId: target.itemId,
            generation: (pendingMutationHighWater[key] ?? 0) + 1,
            updatedAt: Date(),
            fileExtension: book.fileExtension,
            runTimeTicks: book.remoteRunTimeTicks,
        )
        switch edit {
            case .favorite:
                mutation.favoriteValue = book.isFavorite
            case let .progress(action):
                mutation.progressAction = action
                mutation.currentPage = book.currentPage
                mutation.totalPages = book.totalPages
                mutation.chapterProgress = book.chapterProgress
                mutation.isCompleted = book.isCompleted
                mutation.lastReadDate = book.lastReadDate
        }
        store(mutation)
        return mutation
    }

    private func store(_ mutation: PendingRemoteMutation) {
        pendingRemoteMutations[mutation.key] = mutation
        rejectedMutations[mutation.key] = nil
        unverifiedNotFoundGenerations[mutation.key] = nil
        pendingMutationHighWater[mutation.key] = mutation.generation
        touch(mutation.key)
    }

    private func touch(_ key: PendingRemoteMutationKey) {
        mutationSequence &+= 1
        lastTouchedSequence[key] = mutationSequence
    }

    // MARK: - Removal

    /// Removes a confirmed, rejected or outdated mutation unless a newer edit replaced it meanwhile. `alongside` is
    /// persisted in the same transaction. Touching the key keeps an already requested listing from undoing the edit.
    func removePendingMutation(
        _ mutation: PendingRemoteMutation,
        alongside: (inout PersistenceBatch) -> Void = { _ in },
    ) {
        let key = mutation.key
        guard pendingRemoteMutations[key]?.generation == mutation.generation else { return }
        clearPendingState(for: key)
        touch(key)
        writer?.enqueue { batch in
            alongside(&batch)
            batch.deletePendingMutation(storageKey: mutation.id)
        }
    }

    /// In-memory part of deleting books (their outbox rows are deleted in the caller's transaction).
    func forgetPendingMutations(forBookIds ids: Set<String>) {
        for key in pendingRemoteMutations.keys where ids.contains(key.bookId) {
            clearPendingState(for: key)
        }
    }

    /// Forgets all edits after their rows were erased. Generations start over with the new database.
    func clearOutboxState() {
        for key in pendingRemoteMutations.keys {
            clearPendingState(for: key)
        }
        pendingMutationHighWater.removeAll()
        lastTouchedSequence.removeAll()
        lastProgressPushAt.removeAll()
    }

    private func clearPendingState(for key: PendingRemoteMutationKey) {
        pendingRemoteMutations[key] = nil
        pendingPersistenceSeq[key] = nil
        requiresRecencyCheckKeys.remove(key)
        rejectedMutations[key] = nil
        unverifiedNotFoundGenerations[key] = nil
        clearOutboxRetry(for: key)
        progressPushDelayTasks.removeValue(forKey: key)?.cancel()
    }

    /// Settles the edits of `scope` that were answered with HTTP 404, using a complete, verified listing. Those of items
    /// it does not contain are forgotten; the caller deletes their rows (`droppedStorageKeys`) in the transaction that
    /// applies the listing. Those of listed items stay queued, and `hasConfirmedPresent` tells that they can be sent again.
    /// `eligibleGenerations` are the 404s known before the listing was requested. The listing may predate any later one,
    /// so its silence proves nothing about them: they wait for the next listing.
    /// Edits that never got a 404 are left alone, e.g. those of hidden books waiting for their return.
    func resolveUnverifiedNotFoundMutations(
        presentRemoteItemIds: Set<String>,
        scope: JellyfinLibraryScope,
        eligibleGenerations: [PendingRemoteMutationKey: Int64],
    ) -> (droppedStorageKeys: [String], hasConfirmedPresent: Bool) {
        var droppedStorageKeys: [String] = []
        var hasConfirmedPresent = false
        for (key, generation) in unverifiedNotFoundGenerations
            where key.serverId == scope.stableServerId && key.userId == scope.stableUserId
        {
            guard let mutation = pendingRemoteMutations[key], mutation.generation == generation else {
                unverifiedNotFoundGenerations[key] = nil
                continue
            }
            if presentRemoteItemIds.contains(mutation.jellyfinItemId) {
                unverifiedNotFoundGenerations[key] = nil
                hasConfirmedPresent = true
            } else if eligibleGenerations[key] == generation {
                clearPendingState(for: key)
                touch(key)
                droppedStorageKeys.append(mutation.id)
            }
        }
        return (droppedStorageKeys, hasConfirmedPresent)
    }

    // MARK: - Launch

    /// Merges the persisted outbox. An edit made before the launch load finished wins over its persisted predecessor.
    func hydratePersistedOutbox(_ persisted: [PendingRemoteMutation]) {
        for disk in persisted {
            let key = disk.key
            pendingMutationHighWater[key] = max(pendingMutationHighWater[key] ?? 0, disk.generation)
            if var memory = pendingRemoteMutations[key] {
                memory.generation = max(memory.generation, disk.generation) + 1
                store(memory)
                pendingPersistenceSeq[key] = writer?.enqueue { $0.upsertPendingMutation(memory) }
            } else {
                pendingRemoteMutations[key] = disk
                requiresRecencyCheckKeys.insert(key)
            }
        }
        hasHydratedOutbox = true
    }

    /// Copies favorite / progress edits made before the launch load finished onto the loaded rows of the same books
    /// and returns the changed rows. Mutations restored from disk are not considered: their edit is already part of
    /// the loaded row, and the in-memory row may be older.
    func overlayUnsentEdits(from memory: [MangaItem], onto loaded: inout [MangaItem]) -> [MangaItem] {
        let memoryById = Dictionary(memory.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fieldsById: [String: Set<RemoteMutationField>] = [:]
        for key in pendingRemoteMutations.keys where lastTouchedSequence[key] != nil && memoryById[key.bookId] != nil {
            fieldsById[key.bookId, default: []].insert(key.field)
        }
        guard !fieldsById.isEmpty else { return [] }
        var changed: [MangaItem] = []
        for index in loaded.indices {
            guard let fields = fieldsById[loaded[index].id], let edited = memoryById[loaded[index].id] else { continue }
            if fields.contains(.favorite) {
                loaded[index].isFavorite = edited.isFavorite
            }
            if fields.contains(.progress) {
                loaded[index].copyReadingProgress(from: edited)
            }
            changed.append(loaded[index])
        }
        return changed
    }

    // MARK: - Reconciliation Fence

    /// Must be captured before the server listing is requested.
    public func captureReconciliationFence(for scope: JellyfinLibraryScope) -> ReconciliationFence {
        var pending = PendingMutationProtection()
        for key in pendingRemoteMutations.keys
            where key.serverId == scope.stableServerId && key.userId == scope.stableUserId
        {
            pending.protectedFieldsByBookId[key.bookId, default: []].insert(key.field)
        }
        return ReconciliationFence(
            scope: scope,
            capturedSequence: mutationSequence,
            initiallyPending: pending,
            eligibleNotFoundGenerations: unverifiedNotFoundGenerations,
        )
    }

    /// User-data fields of a book the fenced listing must not overwrite.
    func protectedFields(forBookId bookId: String, fence: ReconciliationFence) -> Set<RemoteMutationField> {
        var fields = fence.initiallyPending.fields(forBookId: bookId)
        guard let serverId = fence.scope.stableServerId, let userId = fence.scope.stableUserId else { return fields }
        for field in [RemoteMutationField.favorite, .progress] {
            let key = PendingRemoteMutationKey(serverId: serverId, userId: userId, bookId: bookId, field: field)
            if pendingRemoteMutations[key] != nil || (lastTouchedSequence[key] ?? 0) > fence.capturedSequence {
                fields.insert(field)
            }
        }
        return fields
    }
}

extension MangaItem {
    /// Everything `updateReadingProgress` / `markAsUnread` change. An unknown page count never replaces a known one.
    fileprivate mutating func copyReadingProgress(from other: MangaItem) {
        currentPage = other.currentPage
        chapterProgress = other.chapterProgress
        if other.totalPages > 0 {
            totalPages = other.totalPages
        }
        isCompleted = other.isCompleted
        lastReadDate = other.lastReadDate
        syncedPositionTicks = other.syncedPositionTicks
        syncedProgressRatio = other.syncedProgressRatio
    }
}

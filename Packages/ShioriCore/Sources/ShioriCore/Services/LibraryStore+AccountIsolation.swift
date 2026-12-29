import Foundation

extension LibraryStore {
    static let offlineRetainedScopeKey = "shiori.library.offlineRetainedScope"
    static let legacyVerifiedOwnersKey = "shiori.library.legacyVerifiedOwners"

    // MARK: - Lookup

    /// The live book from the active catalog; `nil` when it is absent, hidden or belongs to another account.
    public func activeBook(id: String) -> MangaItem? {
        catalog.book(id: id)
    }

    /// Every book in memory, whoever it belongs to.
    var allKnownBooks: [MangaItem] {
        catalog.peekAll() + hiddenRemoteBooks.values + inactiveAccountRemoteBooks.values + ambiguousLegacyRemoteBooks.values
    }

    /// IDs that must not be reused for books of the active account: those of other accounts' rows and of stored rows this
    /// version cannot read.
    var reservedBookIds: Set<String> {
        Set(inactiveAccountRemoteBooks.keys)
            .union(ambiguousLegacyRemoteBooks.keys)
            .union(skippedPersistedBookIds)
    }

    // MARK: - Partitioning

    var accountContext: LibraryAccountPartition.Context {
        let viewer: LibraryAccountPartition.Context.Viewer = if let session = jellyfinClient.session {
            .account(JellyfinLibraryScope(session: session))
        } else {
            switch offlineScopePolicy {
                case let .scope(retained): .downloads(of: retained, localFileNames: downloadManager.cachedFileNames)
                case .nobody: .nobody
                case nil: .undecided(localFileNames: downloadManager.cachedFileNames)
            }
        }
        return .init(viewer: viewer, recordedLegacyOwners: legacyVerifiedOwners)
    }

    /// Stores the account that signs in first as the owner of the server's unstamped rows, so no later account can claim
    /// them. Call only when every stored row is known.
    func recordLegacyOwnerOfCurrentSession() {
        guard let session = jellyfinClient.session else { return }
        let scope = JellyfinLibraryScope(session: session)
        let url = JellyfinLibraryScope.normalizedURL(scope.serverURL)
        guard legacyVerifiedOwners[url] == nil,
              LibraryAccountPartition.legacyOwner(for: scope, among: allKnownBooks, recorded: legacyVerifiedOwners) != nil
        else { return }
        legacyVerifiedOwners[url] = scope
    }

    /// Splits `rows` for the current viewer and publishes the result at once: derived groupings are rebuilt before this
    /// returns, so no view can show the previous account's groups.
    func publishBooks(_ rows: [MangaItem]) {
        let partition = LibraryAccountPartition(rows, context: accountContext)
        setBooksOutsideCatalog(from: partition)
        catalog.replaceAll(partition.visible, rebuildSynchronously: true)
        readingState.load(
            books: partition.visible,
            bookmarks: readingState.allPersistedBookmarks,
            history: readingState.allPersistedHistory,
            visibleBookIds: partition.annotatedBookIds,
        )
        if let lastActiveBookId, !catalog.contains(id: lastActiveBookId) {
            self.lastActiveBookId = nil
        }
    }

    /// Call after a downloaded file appeared or went away. While signed out only downloaded books are shown, so the split
    /// depends on it; otherwise this does nothing.
    func republishRetainedDownloads() {
        guard accountContext.viewer.requiredFileNames != nil else { return }
        publishBooks(allKnownBooks)
    }

    func setBooksOutsideCatalog(from partition: LibraryAccountPartition) {
        hiddenRemoteBooks = partition.hidden
        inactiveAccountRemoteBooks = partition.inactive
        ambiguousLegacyRemoteBooks = partition.ambiguous
    }

    // MARK: - Session Changes

    /// Switches the library to the client's current session. Runs synchronously inside every sign-in and sign-out
    /// (see `JellyfinClient.addSessionChangeObserver`); does nothing when the session is already bound.
    public func rebindToCurrentSession() {
        let scope = jellyfinClient.session.map(JellyfinLibraryScope.init(session:))
        guard boundSessionEpoch != jellyfinClient.sessionEpoch || boundScope != scope else { return }
        boundSessionEpoch = jellyfinClient.sessionEpoch
        boundScope = scope
        // Retries of the previous login must not run in this one.
        resetOutboxBackoff()
        // The erasure publishes its own, empty library when it is done.
        guard !isErasingLibrary else { return }
        if scope != nil {
            offlineScopePolicy = .nobody
            unfinishedErasureScope = nil
        }
        downloadManager.cancelDownloads(notMatchingScope: scope)
        downloadManager.resumeWaitingDownloads(with: jellyfinClient)
        sharedCaches.resetCovers()
        publishBooks(allKnownBooks)
        if catalog.isLoaded, !persistenceLoadFailed {
            recordLegacyOwnerOfCurrentSession()
        }
        activeSessionRevision += 1
    }

    // MARK: - Signing Out

    /// Signs out and permanently deletes everything stored for the account: its books, files, bookmarks, history, unsent
    /// edits and folder listings. Local books and other accounts are untouched.
    ///
    /// Throws when anything could not be erased. The account is signed out nevertheless; books whose files are still on
    /// disk stay stored (but invisible), so that calling this again, or after another login, can finish the job.
    public func signOutAndClearRemoteAccountData() async throws {
        let scope = boundScope ?? retainedOfflineScope ?? unfinishedErasureScope
        offlineScopePolicy = .nobody
        var fileError: LocalFileErasureError?
        if let scope {
            unfinishedErasureScope = scope
            let rows = allKnownBooks
            let legacyOwner = LibraryAccountPartition.legacyOwner(for: scope, among: rows, recorded: legacyVerifiedOwners)
            let owned = rows.filter { scope.owns($0, verifiedLegacyOwner: legacyOwner) }
            do {
                try downloadManager.eraseLocalFiles(of: owned)
            } catch let error as LocalFileErasureError {
                fileError = error
            }
            removeBooks(owned.filter { fileError?.failures[$0.id] == nil })
            for mutation in pendingRemoteMutations.values
                where mutation.key.serverId == scope.stableServerId && mutation.key.userId == scope.stableUserId
            {
                removePendingMutation(mutation)
            }
        }
        if jellyfinClient.session != nil {
            jellyfinClient.signOut()
        } else {
            sharedCaches.resetCovers()
            publishBooks(allKnownBooks)
            activeSessionRevision += 1
        }
        // Before anything suspends: the login of whoever signs in next must not be hit.
        let credentials = Result { try jellyfinClient.eraseStoredCredentials() }
        guard !persistenceLoadFailed, let writer, let dataStore else { throw PersistenceWriteError.readOnlyStore }
        try await writer.flush()
        if let scope {
            if let key = scope.folderScopeKey {
                try dataStore.deleteCachedJellyfinFolders(serverId: key)
            }
            // Listings cached before they were separated by account.
            if let serverId = scope.stableServerId {
                try dataStore.deleteCachedJellyfinFolders(serverId: serverId)
            }
        }
        try credentials.get()
        if let fileError {
            throw fileError
        }
        unfinishedErasureScope = nil
    }

    /// Signs out but keeps showing the account's downloaded books, so they stay readable offline. Its other books stay
    /// stored and come back with the next login.
    public func signOutKeepingDownloads() {
        // Stored first: signing out splits the library again right away.
        if let boundScope {
            offlineScopePolicy = .scope(boundScope)
        }
        jellyfinClient.signOut()
        sharedCaches.clearCoverMemory()
    }

    /// Whether the user signed out, kept the downloads, and books of that account are still stored, visible or not.
    public var hasRetainedOfflineLibrary: Bool {
        guard jellyfinClient.session == nil, retainedOfflineScope != nil else { return false }
        return catalog.books.contains { $0.source == .jellyfin } || !hiddenRemoteBooks.isEmpty
    }

    private var retainedOfflineScope: JellyfinLibraryScope? {
        if case let .scope(scope) = offlineScopePolicy {
            return scope
        }
        return nil
    }
}

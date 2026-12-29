import Foundation

/// Pure, `nonisolated` full-snapshot reconciliation planning (safe on detached tasks).
extension LibrarySyncPlanner {
    /// Parses one remote item into authoritative server-owned metadata for `scope`.
    public static func patch(for jfItem: JellyfinBaseItem, scope: JellyfinLibraryScope) -> RemoteBookPatch {
        let pathHints = inferPathHints(from: jfItem.path, title: jfItem.name)
        let validJFSeries = cleanMetadataValue(jfItem.seriesName)
        let inferredSeries = validJFSeries ?? pathHints.series ?? MangaItem.inferSeriesName(from: jfItem.name)
        let inferredVolume = jfItem.indexNumber.map(Double.init) ?? MangaItem.inferVolumeNumber(from: jfItem.name)
        let rawAuthor = cleanMetadataValue(jfItem.primaryAuthor) ?? pathHints.author
        let parsedAuthors = MangaItem.parseAuthors(from: rawAuthor, bookTitle: jfItem.name)
        return RemoteBookPatch(
            bookId: scope.canonicalBookId(forItemId: jfItem.id),
            jellyfinItemId: jfItem.id,
            jellyfinServerId: scope.stableServerId,
            jellyfinUserId: scope.stableUserId,
            serverURL: scope.serverURL,
            title: jfItem.name,
            seriesName: inferredSeries,
            volumeNumber: inferredVolume,
            author: parsedAuthors.isEmpty ? nil : parsedAuthors.joined(separator: ", "),
            overview: jfItem.overview,
            jellyfinParentId: jfItem.parentId,
            primaryImageTag: jfItem.primaryImageTag,
            fileExtension: jfItem.inferredExtension,
            tags: jfItem.tags ?? [],
            genres: jfItem.genres ?? [],
            publicationYear: jfItem.resolvedYear,
            dateCreated: jfItem.parsedDateCreated,
            remoteUserData: jfItem.userData,
            remoteLastPlayedDate: jfItem.userData?.parsedLastPlayedDate,
            remoteRunTimeTicks: jfItem.runTimeTicks,
        )
    }

    /// Reconciles a **complete, verified** remote snapshot against the active catalog and the hidden rows.
    ///
    /// - Active rows matched by canonical book ID win over rows matched only by `jellyfinItemId`; ties between
    ///   several rows sharing a `jellyfinItemId` resolve to the lowest book ID.
    /// - Hidden rows that reappear are revived (never replaced by a fresh row, which would reset progress).
    /// - Owned active rows absent from the snapshot become hide candidates unless they have a local file name.
    /// - Rows created before IDs were account-specific are updated in place, keeping their ID, files and annotations.
    /// - `reservedIds` belong to rows of other accounts; an item resolving to one is skipped, never inserted over it.
    /// - `verifiedLegacyOwner` see `JellyfinLibraryScope.owns`.
    /// - An empty `remote` (explicit zero) is valid: every owned remote-only row becomes a hide candidate.
    public static func reconcile(
        active: [MangaItem],
        hidden: [MangaItem],
        reservedIds: Set<String> = [],
        remote: [JellyfinBaseItem],
        scope: JellyfinLibraryScope,
        verifiedLegacyOwner: JellyfinLibraryScope? = nil,
        now: Date = Date(),
    ) -> JellyfinReconciliationPlan {
        let owner = RowOwner(scope: scope, verifiedLegacyOwner: verifiedLegacyOwner)
        let rows = (active: RowIndex(active), hidden: RowIndex(hidden))
        var plan = JellyfinReconciliationPlan()
        plan.remoteCount = remote.count
        plan.verifiedLegacyOwner = verifiedLegacyOwner
        var claimed = Set<String>()
        var seenRemote = Set<String>()

        for jfItem in remote {
            let itemId = jfItem.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !itemId.isEmpty, seenRemote.insert(jfItem.id).inserted else {
                plan.collisions.append(jfItem.id)
                continue
            }
            let patch = patch(for: jfItem, scope: scope)
            switch resolve(patch: patch, rows: rows, reservedIds: reservedIds, owner: owner, claimed: claimed) {
                case let .active(row):
                    claimed.insert(row.id)
                    var after = row
                    patch.apply(to: &after)
                    guard after != row else { continue }
                    plan.updates.append(PlannedBookUpdate(
                        bookId: row.id,
                        patch: patch,
                        plannedAfter: after,
                        derived: BookDerived(book: after),
                    ))
                case let .hidden(row):
                    claimed.insert(row.id)
                    plan.restorations.append((row.id, patch))
                case .new:
                    claimed.insert(patch.bookId)
                    let book = patch.makeBook(now: now)
                    plan.insertions.append((book, BookDerived(book: book)))
                case .collision:
                    plan.collisions.append(jfItem.id)
            }
        }

        plan.presentRemoteItemIds = seenRemote

        for row in active where !claimed.contains(row.id) && row.localFileName == nil && owner.owns(row) {
            plan.hideCandidates.append(row.id)
        }
        return plan
    }

    private enum Resolution {
        case active(MangaItem)
        case hidden(MangaItem)
        case new
        case collision
    }

    private struct RowOwner {
        let scope: JellyfinLibraryScope
        let verifiedLegacyOwner: JellyfinLibraryScope?

        func owns(_ book: MangaItem) -> Bool {
            scope.owns(book, verifiedLegacyOwner: verifiedLegacyOwner)
        }
    }

    private static func resolve(
        patch: RemoteBookPatch,
        rows: (active: RowIndex, hidden: RowIndex),
        reservedIds: Set<String>,
        owner: RowOwner,
        claimed: Set<String>,
    ) -> Resolution {
        // The canonical book ID is authoritative: if it is taken by a row we must not touch, skip the item.
        if let row = rows.active.byId[patch.bookId] {
            return owner.owns(row) && !claimed.contains(row.id) ? .active(row) : .collision
        }
        if let row = rows.hidden.byId[patch.bookId] {
            return owner.owns(row) && !claimed.contains(row.id) ? .hidden(row) : .collision
        }
        if reservedIds.contains(patch.bookId) {
            return .collision
        }
        if let row = rows.active.firstAdoptable(jellyfinItemId: patch.jellyfinItemId, owner: owner, claimed: claimed) {
            return .active(row)
        }
        if let row = rows.hidden.firstAdoptable(jellyfinItemId: patch.jellyfinItemId, owner: owner, claimed: claimed) {
            return .hidden(row)
        }
        if claimed.contains(patch.bookId) {
            return .collision
        }
        return .new
    }

    private struct RowIndex {
        var byId: [String: MangaItem] = [:]
        /// Jellyfin rows per `jellyfinItemId`, sorted by book ID (deterministic winner).
        var byJellyfinId: [String: [MangaItem]] = [:]

        init(_ rows: [MangaItem]) {
            byId.reserveCapacity(rows.count)
            for row in rows {
                if byId[row.id] == nil {
                    byId[row.id] = row
                }
                if row.source == .jellyfin, let jfId = row.jellyfinItemId {
                    byJellyfinId[jfId, default: []].append(row)
                }
            }
            for key in byJellyfinId.keys {
                byJellyfinId[key]?.sort { $0.id < $1.id }
            }
        }

        func firstAdoptable(jellyfinItemId: String, owner: RowOwner, claimed: Set<String>) -> MangaItem? {
            byJellyfinId[jellyfinItemId]?.first { !claimed.contains($0.id) && owner.owns($0) }
        }
    }
}

import Foundation

private struct PersistedShioriState: Codable {
    var books: [MangaItem]
    var bookmarks: [ShioriBookmark]
    var history: [ReadingHistoryEntry]
    var shelves: [CustomShelf]
    var settings: ReaderSettings
    var didSeedSamples: Bool
}

extension LibraryStore {
    // MARK: - Launch Load (background)

    private struct LoadedState: Sendable {
        var books: [MangaItem]
        var derived: [String: BookDerived]
        var snapshot: CatalogDerivedSnapshot
        var bookmarks: [ShioriBookmark]
        var history: [ReadingHistoryEntry]
        var shelves: [CustomShelf]
        var sanitizedChanges: [MangaItem]
        var legacySettings: ReaderSettings?
        var legacyDidSeed: Bool?
        var fromLegacy: Bool
    }

    // swiftlint:disable:next cyclomatic_complexity
    func loadPersistedState() async {
        defer {
            catalog.isLoaded = true
        }
        guard let writer else { return }
        let actor = await writer.persistenceActor()
        let snapshot = await actor.loadSnapshot()
        let needsSanitize = (defaults?.integer(forKey: Self.sanitizedVersionKey) ?? 0) < LibrarySyncPlanner.catalogSchemaVersion
        let legacyURL = legacyStateURL
        let unknownAuthor = ShioriL10n.text("作者不明")

        let loaded: LoadedState? = await Task.detached(priority: .userInitiated) {
            var books = snapshot.books
            var bookmarks = snapshot.bookmarks
            var history = snapshot.history
            var shelves = snapshot.shelves
            var legacySettings: ReaderSettings?
            var legacyDidSeed: Bool?
            var fromLegacy = false
            var sanitize = needsSanitize

            if books.isEmpty {
                // One-time migration from the legacy JSON file.
                guard let legacyURL,
                      let data = try? Data(contentsOf: legacyURL),
                      let state = try? JSONDecoder().decode(PersistedShioriState.self, from: data)
                else {
                    return nil
                }
                books = state.books
                bookmarks = state.bookmarks
                history = state.history
                shelves = state.shelves.filter { $0.id != "shelf-reading" && $0.id != "shelf-favorites" }
                legacySettings = state.settings
                legacyDidSeed = state.didSeedSamples
                fromLegacy = true
                sanitize = true
            }

            var changes: [MangaItem] = []
            if sanitize {
                for i in books.indices {
                    let cleaned = LibrarySyncPlanner.sanitizeBook(books[i])
                    if cleaned != books[i] {
                        books[i] = cleaned
                        changes.append(cleaned)
                    }
                }
            }
            let derived = CatalogComputation.derivedMap(for: books)
            // First derived snapshot is built here too, so the first frame after load already has groups.
            let snapshot = CatalogComputation.buildSnapshot(
                books: books,
                derived: derived,
                unknownAuthor: unknownAuthor,
                generation: 0,
            )
            return LoadedState(
                books: books,
                derived: derived,
                snapshot: snapshot,
                bookmarks: bookmarks,
                history: history,
                shelves: shelves.isEmpty ? CustomShelf.defaultShelves : shelves,
                sanitizedChanges: fromLegacy ? books : changes,
                legacySettings: legacySettings,
                legacyDidSeed: legacyDidSeed,
                fromLegacy: fromLegacy,
            )
        }.value

        if needsSanitize {
            defaults?.set(LibrarySyncPlanner.catalogSchemaVersion, forKey: Self.sanitizedVersionKey)
        }
        guard let loaded else { return }

        // Anything inserted before the load finished (e.g. an "Open in" import) is preserved.
        let preexisting = catalog.peekAll()
        var mergedBooks = loaded.books
        var mergedDerived = loaded.derived
        if !preexisting.isEmpty {
            let loadedIds = Set(mergedBooks.map(\.id))
            for book in preexisting where !loadedIds.contains(book.id) {
                mergedBooks.insert(book, at: 0)
                mergedDerived[book.id] = catalog.derived(forBookId: book.id) ?? BookDerived(book: book)
            }
        }
        if mergedBooks.count == loaded.books.count {
            catalog.replaceAll(mergedBooks, derived: mergedDerived, snapshot: loaded.snapshot)
        } else {
            catalog.replaceAll(mergedBooks, derived: mergedDerived)
        }
        catalog.shelves = loaded.shelves
        let mergedBookmarks = loaded.bookmarks + readingState.bookmarks
            .filter { mark in !loaded.bookmarks.contains { $0.id == mark.id } }
        readingState.load(books: mergedBooks, bookmarks: mergedBookmarks, history: loaded.history)

        if let legacySettings = loaded.legacySettings {
            settingsStore.settings = legacySettings
            settingsStore.didSeedSamples = loaded.legacyDidSeed ?? settingsStore.didSeedSamples
            settingsStore.save()
        }
        if !loaded.sanitizedChanges.isEmpty {
            writer.upsertBooks(loaded.sanitizedChanges)
        }
        if loaded.fromLegacy {
            let marks = loaded.bookmarks
            let history = loaded.history
            let shelves = loaded.shelves
            writer.enqueue { batch in
                marks.forEach { batch.upsertBookmark($0) }
                batch.replaceHistory(history)
                batch.replaceShelves(shelves)
            }
        }
        pruneSampleBooksIfRealLibraryExists()
    }
}

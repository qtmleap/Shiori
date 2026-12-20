import Foundation

extension LibraryStore {
    // MARK: - Jellyfin Folder Cache

    public func cachedJellyfinFolder(parentId: String) -> [JellyfinBaseItem] {
        guard let serverId = jellyfinClient.session?.serverId, let dataStore else { return [] }
        return dataStore.fetchCachedJellyfinFolder(serverId: serverId, parentId: parentId)
    }

    /// Small, infrequent write kept on the same (main) context as `cachedJellyfinFolder` reads to avoid
    /// cross-context staleness.
    public func cacheJellyfinFolder(parentId: String, items: [JellyfinBaseItem]) {
        guard let serverId = jellyfinClient.session?.serverId, let dataStore else { return }
        dataStore.saveJellyfinFolder(serverId: serverId, parentId: parentId, items: items)
    }

    // MARK: - Samples

    /// Removes bundled sample books (and their bookmarks/history) once real Jellyfin or local books exist.
    public func pruneSampleBooksIfRealLibraryExists() {
        let all = catalog.peekAll()
        guard all.contains(where: { $0.source != .sample }) else { return }
        let samples = all.filter { $0.source == .sample }
        guard !samples.isEmpty else { return }
        removeBooks(samples)
    }

    public func seedSampleEPUBs() {
        var created: [(book: MangaItem, derived: BookDerived?)] = []
        let existingFileNames = Set(catalog.peekAll().compactMap(\.localFileName))
        for spec in SampleEPUBGenerator.defaultSamples {
            let dest = downloadManager.booksDirectory.appendingPathComponent(spec.fileName)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? SampleEPUBGenerator.generateEPUB(spec: spec, at: dest)
            }
            let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let bookId = "sample-\(spec.fileName)"
            downloadManager.registerLocalFile(named: spec.fileName, bookId: bookId, sizeBytes: size)
            guard !existingFileNames.contains(spec.fileName) else { continue }
            let item = MangaItem(
                id: bookId,
                title: spec.title,
                seriesName: spec.seriesName,
                volumeNumber: spec.volumeNumber,
                author: spec.author,
                overview: nil,
                source: .sample,
                localFileName: spec.fileName,
                fileExtension: "epub",
                fileSizeBytes: size,
                currentPage: 0,
                totalPages: spec.pageCount,
                isCompleted: false,
                isFavorite: spec.volumeNumber == 1,
                preferredDirection: .rtl,
                shelfIds: spec.volumeNumber == 1 ? [] : ["shelf-tsundoku"],
                tags: ["サンプル", "EPUB 3.0", "右開き"],
            )
            created.append((item, nil))
        }
        catalog.insert(created, atFront: false)
        readingState.seed(created.map(\.book))
        settingsStore.didSeedSamples = true
        settingsStore.save()
        writer?.upsertBooks(created.map(\.book))
    }

    // MARK: - Local Import (background)

    private struct ImportedEPUB: Sendable {
        let item: MangaItem
        let derived: BookDerived
        let sizeBytes: Int64?
    }

    /// Copies and parses an EPUB off the main thread, then inserts it at the front of the library.
    /// The security scope stays open for the whole operation.
    public func importLocalEPUB(from securityScopedURL: URL) async throws -> MangaItem {
        let didAccess = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { securityScopedURL.stopAccessingSecurityScopedResource() }
        }
        let booksDirectory = downloadManager.booksDirectory

        let imported: ImportedEPUB = try await Task.detached(priority: .userInitiated) {
            let ext = securityScopedURL.pathExtension.lowercased().isEmpty ? "epub" : securityScopedURL.pathExtension
                .lowercased()
            let bookId = UUID().uuidString
            let destFileName = "\(bookId).\(ext)"
            let destURL = booksDirectory.appendingPathComponent(destFileName)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: securityScopedURL, to: destURL)
            let doc: EPUBDocument
            do {
                doc = try EPUBParser.openCached(url: destURL)
            } catch {
                try? FileManager.default.removeItem(at: destURL)
                throw error
            }
            let rawTitle = doc.metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (rawTitle?.isEmpty == false) ? rawTitle! : securityScopedURL.deletingPathExtension().lastPathComponent
            let size = (try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let item = LibrarySyncPlanner.sanitizeBook(MangaItem(
                id: bookId,
                title: title,
                seriesName: MangaItem.inferSeriesName(from: title),
                volumeNumber: MangaItem.inferVolumeNumber(from: title),
                author: doc.metadata.author,
                source: .local,
                localFileName: destFileName,
                fileExtension: ext,
                fileSizeBytes: size,
                currentPage: 0,
                totalPages: doc.pageCount,
                preferredDirection: doc.metadata.pageProgressionDirection,
            ))
            return ImportedEPUB(item: item, derived: BookDerived(book: item), sizeBytes: size)
        }.value

        let item = imported.item
        downloadManager.registerLocalFile(named: item.localFileName ?? "", bookId: item.id, sizeBytes: imported.sizeBytes)
        catalog.insert([(item, imported.derived)], atFront: true)
        readingState.seed([item])
        writer?.upsertBook(item)
        pruneSampleBooksIfRealLibraryExists()
        return item
    }

    // MARK: - Jellyfin Sync (background parse / merge)

    public func syncBooksFromJellyfin() async {
        guard jellyfinClient.isConnected, !catalog.isSyncingJellyfin else { return }
        catalog.isSyncingJellyfin = true
        defer { catalog.isSyncingJellyfin = false }

        do {
            let remoteItems = try await jellyfinClient.fetchItems(recursive: true, onlyBooks: true)
            if !catalog.isLoaded { await waitUntilLoaded() }
            let existing = catalog.peekAll()
            let serverURL = jellyfinClient.session?.serverURL
            let plan = await Task.detached(priority: .utility) {
                LibrarySyncPlanner.plan(existing: existing, remote: remoteItems, serverURL: serverURL)
            }.value

            // Apply catalog-only patches to the *live* items (reading progress made meanwhile is preserved).
            var impact: CatalogStore.ChangeImpact = .none
            var changed: [MangaItem] = []
            changed.reserveCapacity(plan.updates.count + plan.insertions.count)
            for update in plan.updates {
                guard let result = catalog.update(
                          id: update.patch.bookId,
                          derived: update.derived,
                          { update.patch.apply(to: &$0) },
                      ),
                      result.impact != .none else { continue }
                impact = max(impact, result.impact)
                changed.append(result.book)
                readingState.existingState(for: result.book.id)?.apply(result.book)
            }
            catalog.publish(impact)
            if !plan.insertions.isEmpty {
                catalog.insert(plan.insertions.map { ($0.book, Optional($0.derived)) }, atFront: false)
                readingState.seed(plan.insertions.map(\.book))
                changed.append(contentsOf: plan.insertions.map(\.book))
            }
            readingState.rebuildContinueReading(from: catalog.peekAll())
            pruneSampleBooksIfRealLibraryExists()
            writer?.upsertBooks(changed)
            catalog.lastSyncFailed = false
            catalog.lastSyncMessage = ShioriL10n.text("\(plan.remoteCount) 冊を同期しました")
        } catch {
            catalog.lastSyncFailed = true
            catalog.lastSyncMessage = ShioriL10n.text("同期エラー: \(error.localizedDescription)")
        }
    }
}

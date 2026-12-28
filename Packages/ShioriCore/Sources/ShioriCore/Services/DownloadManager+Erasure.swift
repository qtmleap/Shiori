import Foundation

/// Books whose local files are still on disk after an erasure.
struct LocalFileErasureError: LocalizedError {
    /// By book ID.
    let failures: [String: any Error]
    /// Files of books deleted earlier are still there. They no longer say whose they were.
    let leftoverError: (any Error)?

    var errorDescription: String? {
        PersistenceRecoveryError.filesNotErased.errorDescription
    }
}

extension DownloadManager {
    /// Deletes every local file of `items` and returns only when they are gone. Goes by what is on disk, not by the file
    /// index, which may be outdated. Tries all books and then throws `LocalFileErasureError` for those that failed.
    ///
    /// Also ends their downloads. Unlike `deleteDownloadedFile(for:)` this blocks and never hides a failure.
    func eraseLocalFiles(of items: [MangaItem]) throws {
        cancelDownloads(bookIds: Set(items.map(\.id)))

        var failures: [String: any Error] = [:]
        var leftoverError: (any Error)?
        do {
            (failures, leftoverError) = try removeFiles(of: items)
        } catch {
            leftoverError = error
            // The directory itself is not readable, so nothing is known about any file.
            for item in items {
                failures[item.id] = error
            }
        }
        for item in items where failures[item.id] == nil {
            ledger.discardCompletion(bookId: item.id)
            expectedFileNameById[item.id] = nil
            lastAppliedQualityById[item.id] = nil
            progressById[item.id]?.lastErrorMessage = nil
            progressById[item.id]?.set(.notDownloaded)
        }
        guard failures.isEmpty, leftoverError == nil else {
            throw LocalFileErasureError(failures: failures, leftoverError: leftoverError)
        }
    }

    /// Returns an error for every book that still has a file, and one if anything deleted earlier is still there.
    private func removeFiles(of items: [MangaItem]) throws -> (books: [String: any Error], leftovers: (any Error)?) {
        let manager = FileManager.default
        guard manager.fileExists(atPath: booksDirectory.path) else { return ([:], nil) }
        let names = try manager.contentsOfDirectory(atPath: booksDirectory.path)
        let namesByStem = Dictionary(grouping: names) { ($0 as NSString).deletingPathExtension }
        let hiddenNames = names.filter { $0.hasPrefix(".") }
        let existing = Set(names)

        var errors: [String: any Error] = [:]
        var namesByBook: [String: Set<String>] = [:]
        for item in items {
            var candidates = Set(namesByStem[item.id] ?? [])
            // Left behind by an interrupted replacement (see `DownloadCommitContext.install(at:)`).
            candidates.formUnion(hiddenNames.filter { $0.hasPrefix(".\(item.id).") })
            if let name = item.localFileName, existing.contains(name) {
                candidates.insert(name)
            }
            namesByBook[item.id] = candidates
        }
        var sizes: [String: Int64] = [:]
        for name in Set(namesByBook.values.joined()) {
            let url = booksDirectory.appendingPathComponent(name)
            sizes[name] = DownloadValidator.byteCount(of: url)
            do {
                try manager.removeItem(at: url)
                EPUBParser.evictCachedDocument(for: url)
            } catch {
                errors[name] = error
            }
        }
        // Deleted earlier, but the removal was interrupted or is still running in the background.
        let leftovers = hiddenNames.filter { $0.hasSuffix(Self.discardedFileSuffix) }
        for name in leftovers {
            do {
                try manager.removeItem(at: booksDirectory.appendingPathComponent(name))
            } catch {
                errors[name] = error
            }
        }

        let remaining = try Set(manager.contentsOfDirectory(atPath: booksDirectory.path))
        forgetFiles(sizes.filter { !remaining.contains($0.key) })
        func firstError(among names: some Sequence<String>) -> (any Error)? {
            names.first(where: remaining.contains).map { errors[$0] ?? CocoaError(.fileWriteUnknown) }
        }
        return (namesByBook.compactMapValues { firstError(among: $0) }, firstError(among: leftovers))
    }

    private func forgetFiles(_ sizes: [String: Int64]) {
        guard !sizes.isEmpty else { return }
        localMutationGeneration &+= 1
        // Only indexed files were counted.
        let indexed = sizes.filter { cachedFileNames.contains($0.key) }
        guard !indexed.isEmpty else { return }
        applyFileNames(cachedFileNames.subtracting(indexed.keys))
        downloadedBytes = max(0, downloadedBytes - indexed.values.reduce(0, +))
        localFilesRevision &+= 1
    }
}

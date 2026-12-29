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

/// Outcome of deleting the local files of some books, as verified on disk.
public struct LocalFileDeletionResult: Sendable {
    /// Books of which no file is left.
    public let deletedBookIds: Set<String>
    /// By book ID: books that still have a file. Deleting them can be tried again.
    public let failures: [String: any Error]

    public var failedBookIds: Set<String> {
        Set(failures.keys)
    }

    public var isComplete: Bool {
        failures.isEmpty
    }
}

extension DownloadManager {
    /// Deletes every local file of `items` and returns only when they are gone. Goes by what is on disk, not by the file
    /// index, which may be outdated. Tries all books and then throws `LocalFileErasureError` for those that failed.
    ///
    /// Also ends their downloads. Unlike `deleteDownloadedFile(for:)` this also removes what earlier deletions left
    /// behind, and throws.
    func eraseLocalFiles(of items: [MangaItem]) throws {
        cancelDownloads(bookIds: Set(items.map(\.id)))

        var failures: [String: any Error] = [:]
        var leftoverError: (any Error)?
        do {
            (failures, leftoverError) = try removeVerifiedFiles(of: items, includeDiscardedLeftovers: true)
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

    /// Deletes the files of `items` and checks on disk that they are gone, whether or not the file index knows them.
    /// Returns an error for every book that still has a file. With `includeDiscardedLeftovers`, also removes what
    /// earlier deletions left behind and returns an error if any of that is still there.
    ///
    /// Throws when `booksDirectory` cannot be listed: nothing is known about any file then.
    func removeVerifiedFiles(
        of items: [MangaItem],
        includeDiscardedLeftovers: Bool,
    ) throws -> (books: [String: any Error], leftovers: (any Error)?) {
        let manager = FileManager.default
        let names = try listBooksDirectoryNames(using: manager)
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
            namesByBook[item.id, default: []].formUnion(candidates)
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
        let leftovers = includeDiscardedLeftovers ? hiddenNames.filter { $0.hasSuffix(Self.discardedFileSuffix) } : []
        for name in leftovers {
            do {
                try manager.removeItem(at: booksDirectory.appendingPathComponent(name))
            } catch {
                errors[name] = error
            }
        }

        let remaining = try Set(listBooksDirectoryNames(using: manager))
        forgetFiles(sizes.filter { !remaining.contains($0.key) })
        // What is still there has to stay listed, so that the book can be opened or deleted again.
        let isUnindexed = namesByBook.values.joined().contains { name in
            remaining.contains(name) && !name.hasPrefix(".") && !cachedFileNames.contains(name)
        }
        if isUnindexed {
            refreshLocalFileIndex()
        }
        func firstError(among names: some Sequence<String>) -> (any Error)? {
            names.first(where: remaining.contains).map { errors[$0] ?? CocoaError(.fileWriteUnknown) }
        }
        return (namesByBook.compactMapValues { firstError(among: $0) }, firstError(among: leftovers))
    }

    /// The names in `booksDirectory`; none only when it is confirmed not to exist. Any other failure is thrown:
    /// `fileExists` is also false for a directory that cannot be reached, whose files are still there.
    private func listBooksDirectoryNames(using manager: FileManager) throws -> [String] {
        do {
            // The URL variant on purpose: `contentsOfDirectory(atPath:)` reports a directory behind an unreadable
            // parent as missing.
            return try manager.contentsOfDirectory(at: booksDirectory, includingPropertiesForKeys: nil)
                .map(\.lastPathComponent)
        } catch let error as NSError where Self.isMissingDirectory(error) {
            return []
        }
    }

    private static func isMissingDirectory(_ error: NSError) -> Bool {
        let missingCodes = [NSFileReadNoSuchFileError, NSFileNoSuchFileError]
        if error.domain == NSCocoaErrorDomain, missingCodes.contains(error.code) {
            return true
        }
        let cause = error.domain == NSPOSIXErrorDomain ? error : error.userInfo[NSUnderlyingErrorKey] as? NSError
        return cause?.domain == NSPOSIXErrorDomain && cause?.code == Int(ENOENT)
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

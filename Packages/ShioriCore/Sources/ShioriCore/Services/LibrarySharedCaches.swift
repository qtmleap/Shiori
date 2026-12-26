import Foundation

/// Process-wide caches that hold library content. In-memory stores (tests, previews) leave them alone.
struct LibrarySharedCaches {
    var clearCoverMemory: @MainActor () -> Void
    /// Memory, disk and network connections.
    var resetCovers: @MainActor () -> Void
    /// Removes every trace of book content; throws when something is left.
    var eraseAll: @MainActor () throws -> Void

    static let live = LibrarySharedCaches(
        clearCoverMemory: { CoverImageCache.shared.clearMemoryCache() },
        resetCovers: { CoverImageCache.shared.resetForSessionChange() },
        eraseAll: {
            EPUBParser.clearDocumentCache()
            ImageProcessor.shared.clearCache()
            try EPUBMetaStore.removeAll()
            try CoverImageCache.shared.eraseEverything()
            URLCache.shared.removeAllCachedResponses()
        },
    )

    static let inert = LibrarySharedCaches(clearCoverMemory: {}, resetCovers: {}, eraseAll: {})
}

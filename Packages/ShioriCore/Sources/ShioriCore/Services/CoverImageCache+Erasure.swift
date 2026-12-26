import Foundation
import Nuke

extension CoverImageCache {
    /// Like `resetForSessionChange()`, but returns only once no cover is left on disk; throws otherwise. `DataCache`
    /// ignores failed removals, so the directory itself is checked.
    func eraseEverything() throws {
        resetForSessionChange()
        guard let diskCache else {
            try FileManager.default.eraseContents(of: diskCacheDirectory)
            return
        }
        diskCache.flush()
        // On the queue of the cache, so that none of its own disk accesses can interfere.
        try diskCache.queue.sync { try FileManager.default.eraseContents(of: diskCacheDirectory) }
    }
}

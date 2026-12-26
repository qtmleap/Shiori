import Foundation

extension CatalogStore {
    /// The volume that follows `book` in its series, or `nil` when it is the last one (or not in the catalog).
    /// Other editions of the same volume are skipped.
    public func nextVolume(after book: MangaItem) -> MangaItem? {
        let current = live(book)
        let volumes = seriesBooks(named: derived(for: current).seriesName)
        guard let index = volumes.firstIndex(where: { $0.id == current.id }) else { return nil }
        return volumes[(index + 1)...].first { candidate in
            guard let volume = current.volumeNumber, let next = candidate.volumeNumber else { return true }
            return next > volume
        }
    }
}

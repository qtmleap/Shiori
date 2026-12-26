/// One on-screen page of the paged reader: a spread slot, plus the page within it for text chapters.
/// Image slots always use `subPageIndex == 0`.
struct ReaderPageAddress: Hashable {
    let slotIndex: Int
    let subPageIndex: Int
}

/// Single-page navigation across slots and the text pages inside them.
enum ReaderPageStepper {
    /// Neighbour of `address` in reading order (`delta` is `+1` or `-1`), or `nil` at either end of the book.
    /// Stepping back out of a slot lands on the previous slot's last page. `subPageCount` is only asked for the
    /// slots actually involved, so it may paginate lazily.
    static func step(
        from address: ReaderPageAddress,
        by delta: Int,
        slotCount: Int,
        subPageCount: (Int) -> Int,
    ) -> ReaderPageAddress? {
        let slot = address.slotIndex
        guard abs(delta) == 1, slot >= 0, slot < slotCount else { return nil }
        let count = max(subPageCount(slot), 1)
        // A stale index (the chapter was repaginated into fewer pages) counts as its last page.
        let current = min(max(address.subPageIndex, 0), count - 1)
        let target = current + delta
        if target >= 0, target < count {
            return ReaderPageAddress(slotIndex: slot, subPageIndex: target)
        }
        let neighbour = slot + delta
        guard neighbour >= 0, neighbour < slotCount else { return nil }
        let subPage = delta > 0 ? 0 : max(subPageCount(neighbour), 1) - 1
        return ReaderPageAddress(slotIndex: neighbour, subPageIndex: subPage)
    }
}

import Foundation

public struct SpreadSlot: Identifiable, Equatable, Hashable, Sendable {
    public let id: Int
    public let pageIndices: [Int]

    public init(id: Int, pageIndices: [Int]) {
        self.id = id
        self.pageIndices = pageIndices
    }

    public var primaryPageIndex: Int {
        pageIndices.first ?? 0
    }

    public var lastPageIndex: Int {
        pageIndices.last ?? primaryPageIndex
    }

    public var isSpread: Bool {
        pageIndices.count == 2
    }

    public func visualPair(direction: ReadingDirection) -> (left: Int?, right: Int?) {
        guard pageIndices.count == 2 else {
            return (pageIndices.first, nil)
        }
        switch direction {
            case .rtl:
                return (left: pageIndices[1], right: pageIndices[0])
            case .ltr:
                return (left: pageIndices[0], right: pageIndices[1])
        }
    }

    public func label(totalPages: Int) -> String {
        if pageIndices.count == 2 {
            return "\(pageIndices[0] + 1)-\(pageIndices[1] + 1) / \(totalPages)"
        }
        return "\(primaryPageIndex + 1) / \(totalPages)"
    }
}

public enum SpreadLayoutEngine {
    public static func buildSlots(
        pageCount: Int,
        isDoublePage: Bool,
        singleCoverPage: Bool,
        spreadShift: Bool,
        widePageIndices: Set<Int> = [],
        textPageIndices: Set<Int> = [],
    ) -> [SpreadSlot] {
        guard pageCount > 0 else { return [] }

        if !isDoublePage {
            return (0 ..< pageCount).map { SpreadSlot(id: $0, pageIndices: [$0]) }
        }

        // Wide pages and reflowable text chapters always get a slot of their own: the reader renders text only in
        // single slots, so pairing a text page would leave it hidden.
        let soloPageIndices = widePageIndices.union(textPageIndices)
        var slots: [SpreadSlot] = []
        var idx = 0

        let firstPageAlone = singleCoverPage != spreadShift
        if firstPageAlone && idx < pageCount {
            slots.append(SpreadSlot(id: slots.count, pageIndices: [idx]))
            idx += 1
        }

        while idx < pageCount {
            if soloPageIndices.contains(idx) {
                slots.append(SpreadSlot(id: slots.count, pageIndices: [idx]))
                idx += 1
                continue
            }
            if idx + 1 < pageCount && !soloPageIndices.contains(idx + 1) {
                slots.append(SpreadSlot(id: slots.count, pageIndices: [idx, idx + 1]))
                idx += 2
            } else {
                slots.append(SpreadSlot(id: slots.count, pageIndices: [idx]))
                idx += 1
            }
        }

        return slots
    }

    public static func slotIndex(containing pageIndex: Int, in slots: [SpreadSlot]) -> Int {
        guard !slots.isEmpty else { return 0 }
        if let exact = slots.firstIndex(where: { $0.pageIndices.contains(pageIndex) }) {
            return exact
        }
        return min(max(pageIndex, 0), slots.count - 1)
    }
}

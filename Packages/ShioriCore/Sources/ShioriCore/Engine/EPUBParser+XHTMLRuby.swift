import Foundation
import SwiftSoup

/// Where one ruby base starts and ends in the page being built.
struct RubyBase {
    let segmentCount: Int
    let start: XHTMLTextBuilder.Position
    var end: XHTMLTextBuilder.Position
}

/// Bases and readings of a `<ruby>` that belong together: `漢<rt>かん</rt>`, or all of
/// `<rb>東</rb><rb>京</rb><rt>とう</rt><rt>きょう</rt>`.
private struct RubyGroup {
    var bases: [RubyBase] = []
    var readings: [String] = []
    /// The last base consists of loose nodes and grows with the next one.
    var isLastBaseOpen = false

    /// A reading without a base of its own goes to the last base; a single reading covers all bases.
    var pairs: [(base: RubyBase, reading: String)] {
        guard let first = bases.first, let last = bases.last, !readings.isEmpty else { return [] }
        if readings.count == 1 {
            // An illustration in between put the bases on different pages.
            guard first.segmentCount == last.segmentCount else { return [] }
            return [(RubyBase(segmentCount: last.segmentCount, start: first.start, end: last.end), readings[0])]
        }
        return bases.enumerated().compactMap { index, base in
            guard index < readings.count else { return nil }
            let isLast = index == bases.count - 1
            return (base, isLast ? readings[index...].joined() : readings[index])
        }
    }
}

extension XHTMLContentWalker {
    /// Adds the base text to the page and keeps the readings as annotations. `<rp>` parentheses are dropped.
    func walkRuby(_ ruby: Element) {
        var group = RubyGroup()
        for child in ruby.getChildNodes() {
            // Indentation between the parts of a ruby is not content.
            if let text = child as? TextNode, text.getWholeText().allSatisfy(XHTMLTextBuilder.isBlankCharacter) {
                continue
            }
            guard let element = child as? Element else {
                addBase(child, isLoose: true, to: &group)
                continue
            }
            switch Self.localName(of: element) {
                case "rp":
                    continue
                case "rt":
                    group.readings.append(reading(of: element))
                    group.isLastBaseOpen = false
                case "rtc":
                    // A second container holds readings for the other side of the base, which are not shown.
                    if group.readings.isEmpty {
                        group.readings = readings(inContainer: element)
                    }
                    group.isLastBaseOpen = false
                case let tag:
                    addBase(element, isLoose: tag != "rb", to: &group)
            }
        }
        annotate(group)
    }

    private func annotate(_ group: RubyGroup) {
        for (base, reading) in group.pairs {
            annotate(base, reading: reading)
        }
    }

    /// Adds `node` to the page as (part of) a base. A base after readings starts the next group.
    private func addBase(_ node: Node, isLoose: Bool, to group: inout RubyGroup) {
        if !group.readings.isEmpty {
            annotate(group)
            group = RubyGroup()
        }
        var base = RubyBase(segmentCount: segments.count, start: builder.position, end: builder.position)
        walk(node)
        base.end = builder.position
        if isLoose, group.isLastBaseOpen, let last = group.bases.last, last.segmentCount == base.segmentCount {
            group.bases[group.bases.count - 1].end = base.end
        } else {
            group.bases.append(base)
        }
        group.isLastBaseOpen = isLoose
    }

    private func reading(of element: Element) -> String {
        guard !Self.isHidden(element) else { return "" }
        return plainText(of: element, lineSeparator: "")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func readings(inContainer container: Element) -> [String] {
        let children = container.children().array().filter { Self.localName(of: $0) == "rt" }
        return children.isEmpty ? [reading(of: container)] : children.map(reading)
    }
}

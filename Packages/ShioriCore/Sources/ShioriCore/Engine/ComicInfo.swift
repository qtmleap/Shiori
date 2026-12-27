import Foundation
import SwiftSoup
import ZIPFoundation

/// The parts of a comic archive's `ComicInfo.xml` (ComicRack, Kavita, Komga) that Shiori uses.
struct ComicInfo: Equatable, Sendable {
    static let fileName = "comicinfo.xml"
    /// The real files take a few KiB, even with an entry per page.
    static let maxBytes = 4 << 20

    var title: String?
    var series: String?
    /// `Number`, or `Volume` when there is none. Never a year, which some tools write there.
    var number: Double?
    /// Writer and penciller, separated by commas (see `MangaItem.parseAuthors(from:bookTitle:)`, which removes
    /// duplicates).
    var author: String?

    init(title: String? = nil, series: String? = nil, number: Double? = nil, author: String? = nil) {
        self.title = title
        self.series = series
        self.number = number
        self.author = author
    }

    /// `nil` when `xml` is no `ComicInfo` document.
    init?(xml: String) {
        let markup = xml.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines))
        guard let document = try? SwiftSoup.parse(markup, "", Parser.xmlParser()),
              let root = document.children().first(where: { $0.tagName().lowercased() == "comicinfo" }) else { return nil }
        var values: [String: String] = [:]
        for element in root.children() {
            let name = element.tagName().lowercased()
            guard values[name] == nil, let text = try? element.text() else { continue }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                values[name] = value
            }
        }
        let authors = ["writer", "penciller"].compactMap { values[$0] }
        self.init(
            title: values["title"],
            series: values["series"],
            number: Self.number(values["number"]) ?? Self.number(values["volume"]),
            author: authors.isEmpty ? nil : authors.joined(separator: ", "),
        )
    }

    /// Reads the file next to the pages. Some archives keep everything in a folder; the outermost file counts.
    static func read(from archive: Archive, lookup: [String: Entry], paths: [String]) -> ComicInfo? {
        let candidates = paths.filter {
            ($0 as NSString).lastPathComponent.lowercased() == fileName && !$0.lowercased().contains("__macosx")
        }
        let depth: (String) -> Int = { $0.split(separator: "/").count }
        guard let path = candidates.min(by: { (depth($0), $0) < (depth($1), $1) }) else { return nil }
        return EPUBParser.extractString(from: archive, lookup: lookup, path: path, maxBytes: maxBytes)
            .flatMap(ComicInfo.init(xml:))
    }

    private static func number(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let digits = MangaItem.normalizeFullwidthASCII(raw)
        guard digits.wholeMatch(of: #/[0-9]{1,6}(?:\.[0-9]{1,3})?/#) != nil, let value = Double(digits),
              !MangaItem.isPublicationYear(value) else { return nil }
        return value
    }
}

import Foundation
import SwiftSoup
import UIKit
import ZIPFoundation

extension EPUBParser {
    // MARK: Fast cover extraction

    /// Extracts only the cover image: reads `container.xml` -> OPF -> cover entry (or the first image of a CBZ) and
    /// decodes it with ImageIO at no more than `maxPixelDimension`. Parses no spine XHTML, uses no document cache.
    /// The cover of a PDF is its first page.
    public static func extractCoverImageFast(from url: URL, maxPixelDimension: CGFloat = 600) -> UIImage? {
        if PDFDocumentReader.isPDF(at: url) {
            return (try? PDFDocumentReader(url: url))?
                .renderPage(at: 0, maxPixelDimension: maxPixelDimension, isForeground: true)
        }
        guard let archive = try? Archive(url: url, accessMode: .read) else { return nil }

        var entryLookup: [String: Entry] = [:]
        var imagePaths: [String] = []
        for entry in archive where entry.type == .file {
            let norm = normalizePath(entry.path)
            entryLookup[norm] = entry
            entryLookup[norm.lowercased()] = entry
            if isImagePath(norm), !norm.lowercased().contains("__macosx"),
               !(norm as NSString).lastPathComponent.hasPrefix(".")
            {
                imagePaths.append(norm)
            }
        }

        func decode(_ path: String) -> UIImage? {
            let norm = normalizePath(path)
            guard let entry = entryLookup[norm] ?? entryLookup[norm.lowercased()],
                  let data = try? archive.extractBounded(entry, skipCRC32: true) else { return nil }
            return EPUBDocument.decodeImage(from: data, maxPixelDimension: maxPixelDimension)?.image
        }

        let hasContainer = entryLookup["META-INF/container.xml"] != nil || entryLookup["meta-inf/container.xml"] != nil
        if hasContainer, let coverPath = fastCoverPath(archive: archive, lookup: entryLookup), let image = decode(coverPath) {
            return image
        }
        // CBZ / broken EPUB: first image in natural order.
        let sorted = imagePaths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for path in sorted.prefix(3) {
            if let image = decode(path) {
                return image
            }
        }
        return nil
    }

    // swiftlint:disable cyclomatic_complexity
    /// OPF-only cover lookup (no spine XHTML parsing).
    private static func fastCoverPath(archive: Archive, lookup: [String: Entry]) -> String? {
        guard let containerXML = extractString(from: archive, lookup: lookup, path: "META-INF/container.xml"),
              let containerDoc = try? SwiftSoup.parse(containerXML, "", Parser.xmlParser()),
              let opfRawPath = try? containerDoc.select("*|rootfile[full-path]").first()?.attr("full-path"),
              !opfRawPath.isEmpty else { return nil }
        let normalizedOPF = normalizePath(opfRawPath)
        guard let opfXML = extractString(from: archive, lookup: lookup, path: normalizedOPF),
              let opfDoc = try? SwiftSoup.parse(opfXML, "", Parser.xmlParser()) else { return nil }
        let opfDir = (normalizedOPF as NSString).deletingLastPathComponent

        var coverMetaId: String?
        if let metaNodes = try? opfDoc.select("*|metadata > *|meta").array() {
            for meta in metaNodes where ((try? meta.attr("name").lowercased()) ?? "") == "cover" {
                let content = (try? meta.attr("content")) ?? ""
                if !content.isEmpty {
                    coverMetaId = content
                }
            }
        }
        var firstImageHref: String?
        var coverByProperty: String?
        var coverByMeta: String?
        var coverByName: String?
        if let items = try? opfDoc.select("*|manifest > *|item").array() {
            for el in items {
                guard let href = try? el.attr("href"), !href.isEmpty else { continue }
                let id = (try? el.attr("id")) ?? ""
                let mediaType = (try? el.attr("media-type")) ?? ""
                let props = (try? el.attr("properties")) ?? ""
                let isImage = mediaType.hasPrefix("image/") || isImagePath(href)
                guard isImage else { continue }
                if props.contains("cover-image") {
                    coverByProperty = coverByProperty ?? href
                }
                if let coverMetaId, id == coverMetaId {
                    coverByMeta = coverByMeta ?? href
                }
                if coverByName == nil, id.lowercased().contains("cover") || href.lowercased().contains("cover") {
                    coverByName = href
                }
                if firstImageHref == nil {
                    firstImageHref = href
                }
            }
        }
        guard let href = coverByProperty ?? coverByMeta ?? coverByName ?? firstImageHref else { return nil }
        return resolveRelative(href, baseDir: opfDir)
    }
    // swiftlint:enable cyclomatic_complexity
}

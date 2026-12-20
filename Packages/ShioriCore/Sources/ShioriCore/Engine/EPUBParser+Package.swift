import Foundation
import SwiftSoup
import ZIPFoundation

extension EPUBParser {
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func parseEPUB(
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        allPaths: [String],
        fingerprint: EPUBFileFingerprint?,
    ) throws -> EPUBDocument {
        // 1. META-INF/container.xml via SwiftSoup XML parser
        guard let containerXML = extractString(from: archive, lookup: entryLookup, path: "META-INF/container.xml"),
              let containerDoc = try? SwiftSoup.parse(containerXML, "", Parser.xmlParser()),
              let opfRawPath = try? containerDoc.select("rootfile[full-path]").first()?.attr("full-path"),
              !opfRawPath.isEmpty
        else {
            throw EPUBParserError.missingContainer
        }

        let normalizedOPF = normalizePath(opfRawPath)
        guard let opfXML = extractString(from: archive, lookup: entryLookup, path: normalizedOPF),
              let opfDoc = try? SwiftSoup.parse(opfXML, "", Parser.xmlParser())
        else {
            throw EPUBParserError.missingOPF
        }

        let opfDir = (normalizedOPF as NSString).deletingLastPathComponent

        // 2. Metadata via SwiftSoup CSS selectors
        let title = try? opfDoc.select("metadata > dc|title, metadata > title").first()?.text()
        let author = try? opfDoc.select("metadata > dc|creator, metadata > creator").first()?.text()
        let language = try? opfDoc.select("metadata > dc|language, metadata > language").first()?.text()

        var isFixedLayout = false
        var coverMetaId: String?
        if let metaNodes = try? opfDoc.select("metadata > meta").array() {
            for meta in metaNodes {
                let name = (try? meta.attr("name").lowercased()) ?? ""
                let property = (try? meta.attr("property").lowercased()) ?? ""
                let content = (try? meta.attr("content")) ?? ""
                let text = (try? meta.text().lowercased()) ?? ""

                if name == "cover", !content.isEmpty {
                    coverMetaId = content
                }
                if (name == "fixed-layout" && content.lowercased() == "true") ||
                    (property == "rendition:layout" && text == "pre-paginated")
                {
                    isFixedLayout = true
                }
            }
        }

        // 3. Manifest
        struct ManifestItem {
            let id: String
            let href: String
            let mediaType: String
            let properties: String
        }
        var manifest: [String: ManifestItem] = [:]
        if let items = try? opfDoc.select("manifest > item").array() {
            for el in items {
                guard let id = try? el.attr("id"), !id.isEmpty,
                      let href = try? el.attr("href"), !href.isEmpty else { continue }
                manifest[id] = ManifestItem(
                    id: id,
                    href: href,
                    mediaType: (try? el.attr("media-type")) ?? "",
                    properties: (try? el.attr("properties")) ?? "",
                )
            }
        }

        // 4. Spine & page-progression-direction (RTL / LTR)
        let spineEl = try? opfDoc.select("spine").first()
        let ppd = (try? spineEl?.attr("page-progression-direction").lowercased()) ?? ""
        let direction: ReadingDirection? = ppd == "rtl" ? .rtl : (ppd == "ltr" ? .ltr : nil)

        // Cover image path
        var coverPath: String?
        if let coverManifest = manifest.values.first(where: { $0.properties.contains("cover-image") }) {
            coverPath = resolveRelative(coverManifest.href, baseDir: opfDir)
        } else if let coverId = coverMetaId, let coverItem = manifest[coverId], coverItem.mediaType.hasPrefix("image/") {
            coverPath = resolveRelative(coverItem.href, baseDir: opfDir)
        }

        // 5. Build pages from spine using SwiftSoup HTML parsing for <img> & <svg><image>
        var pages: [EPUBPage] = []
        var hrefToFirstPage: [String: Int] = [:]

        if let itemrefs = try? opfDoc.select("spine > itemref").array() {
            for ref in itemrefs {
                guard let idref = try? ref.attr("idref"),
                      let manifestItem = manifest[idref] else { continue }
                let spreadHint = try? ref.attr("properties")
                let resolvedPath = resolveRelative(manifestItem.href, baseDir: opfDir)

                if hrefToFirstPage[resolvedPath] == nil {
                    hrefToFirstPage[resolvedPath] = pages.count
                }

                if manifestItem.mediaType.hasPrefix("image/") || isImagePath(resolvedPath) {
                    pages.append(EPUBPage(
                        id: pages.count,
                        content: .image(archivePath: resolvedPath),
                        sourceHref: resolvedPath,
                        spreadHint: spreadHint?.isEmpty == true ? nil : spreadHint,
                    ))
                    continue
                }

                guard let htmlString = extractString(from: archive, lookup: entryLookup, path: resolvedPath) else {
                    continue
                }

                let xhtmlDir = (resolvedPath as NSString).deletingLastPathComponent
                let effectiveSpreadHint: String? = {
                    let base = spreadHint?.isEmpty == true ? nil : spreadHint
                    if fastHasWideViewport(in: htmlString) {
                        return base.map { "\($0) viewport-wide" } ?? "viewport-wide"
                    }
                    return base
                }()

                // Fast path for fixed-layout manga XHTML: extract <img> / <svg><image> via precompiled regex
                // (~50x faster than running 2x SwiftSoup DOM parses per page across 200+ pages).
                var imageRefs = fastExtractImageSources(from: htmlString)
                var htmlDoc: Document?
                if imageRefs.isEmpty {
                    htmlDoc = try? SwiftSoup.parse(htmlString)
                    if let doc = htmlDoc {
                        imageRefs = extractImageSources(from: doc)
                    }
                }
                let matchedImages = imageRefs
                    .map { resolveRelative($0, baseDir: xhtmlDir) }
                    .filter { entryLookup[$0] != nil || entryLookup[$0.lowercased()] != nil }

                if !matchedImages.isEmpty {
                    for imgPath in matchedImages {
                        pages.append(EPUBPage(
                            id: pages.count,
                            content: .image(archivePath: imgPath),
                            sourceHref: resolvedPath,
                            spreadHint: effectiveSpreadHint,
                        ))
                    }
                } else {
                    let doc = htmlDoc ?? (try? SwiftSoup.parse(htmlString))
                    if let doc {
                        let bodyText = (try? doc.body()?.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !bodyText.isEmpty {
                            let heading = (try? doc.select("h1, h2, title").first()?.text())
                            pages.append(EPUBPage(
                                id: pages.count,
                                content: .text(title: heading, body: bodyText),
                                sourceHref: resolvedPath,
                                spreadHint: effectiveSpreadHint,
                            ))
                        }
                    }
                }
            }
        }

        // Fallback if spine had no resolved pages
        if pages.isEmpty {
            let fallbackImages = allPaths
                .filter { isImagePath($0) && !$0.lowercased().contains("__macosx") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for path in fallbackImages {
                pages.append(EPUBPage(id: pages.count, content: .image(archivePath: path), sourceHref: path, spreadHint: nil))
            }
        }

        guard !pages.isEmpty else {
            throw EPUBParserError.emptyBook
        }

        // 6. Table of Contents via SwiftSoup (EPUB 3 nav.xhtml or EPUB 2 toc.ncx)
        var tocEntries: [EPUBTOCEntry] = []
        if let navItem = manifest.values.first(where: { $0.properties.contains("nav") }) {
            let navPath = resolveRelative(navItem.href, baseDir: opfDir)
            if let navHTML = extractString(from: archive, lookup: entryLookup, path: navPath),
               let navDoc = try? SwiftSoup.parse(navHTML),
               let links = try? navDoc.select("nav a[href], a[href]").array()
            {
                let navDir = (navPath as NSString).deletingLastPathComponent
                var seen = Set<String>()
                for link in links {
                    guard let href = try? link.attr("href"),
                          let linkTitle = try? link.text().trimmingCharacters(in: .whitespacesAndNewlines),
                          !linkTitle.isEmpty else { continue }
                    let target = resolveRelative(href, baseDir: navDir)
                    let key = "\(linkTitle)|\(target)"
                    if !seen.contains(key), let pageIdx = hrefToFirstPage[target] {
                        seen.insert(key)
                        tocEntries.append(EPUBTOCEntry(title: linkTitle, pageIndex: pageIdx))
                    }
                }
            }
        } else if let ncxItem = manifest.values.first(where: { $0.mediaType.contains("ncx") || $0.href.hasSuffix(".ncx") }) {
            let ncxPath = resolveRelative(ncxItem.href, baseDir: opfDir)
            if let ncxXML = extractString(from: archive, lookup: entryLookup, path: ncxPath),
               let ncxDoc = try? SwiftSoup.parse(ncxXML, "", Parser.xmlParser()),
               let navPoints = try? ncxDoc.select("navPoint").array()
            {
                let ncxDir = (ncxPath as NSString).deletingLastPathComponent
                for point in navPoints {
                    guard let label = try? point.select("navLabel > text").first()?.text()
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                        let src = try? point.select("content[src]").first()?.attr("src"),
                        !label.isEmpty else { continue }
                    let target = resolveRelative(src, baseDir: ncxDir)
                    if let pageIdx = hrefToFirstPage[target] {
                        tocEntries.append(EPUBTOCEntry(title: label, pageIndex: pageIdx))
                    }
                }
            }
        }

        if coverPath == nil, case let .image(firstImg) = pages.first?.content {
            coverPath = firstImg
        }
        let coverPageIndex: Int? = coverPath.flatMap { path in
            let target = normalizePath(path).lowercased()
            return pages.firstIndex {
                if case let .image(path) = $0.content { return normalizePath(path).lowercased() == target }
                return false
            }
        }

        let metadata = EPUBMetadata(
            title: title?.isEmpty == true ? nil : title,
            author: author?.isEmpty == true ? nil : author,
            language: language?.isEmpty == true ? nil : language,
            pageProgressionDirection: direction,
            isFixedLayout: isFixedLayout || pages.allSatisfy {
                if case .image = $0.content { return true }
                return false
            },
            coverImagePath: coverPath,
        )

        return EPUBDocument(
            url: url,
            archive: archive,
            entryLookup: entryLookup,
            metadata: metadata,
            pages: pages,
            toc: tocEntries,
            coverPageIndex: coverPageIndex,
            fingerprint: fingerprint,
        )
    }

    static func parseImageArchiveFallback(
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        allPaths: [String],
        fingerprint: EPUBFileFingerprint?,
    ) throws -> EPUBDocument {
        let imagePaths = allPaths
            .filter {
                isImagePath($0) && !$0.lowercased().contains("__macosx") && !($0 as NSString).lastPathComponent.hasPrefix(".")
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        guard !imagePaths.isEmpty else {
            throw EPUBParserError.emptyBook
        }

        let pages = imagePaths.enumerated().map { idx, path in
            EPUBPage(id: idx, content: .image(archivePath: path), sourceHref: path, spreadHint: nil)
        }
        let metadata = EPUBMetadata(
            title: url.deletingPathExtension().lastPathComponent,
            author: nil,
            language: "ja",
            pageProgressionDirection: .rtl,
            isFixedLayout: true,
            coverImagePath: imagePaths.first,
        )
        return EPUBDocument(
            url: url,
            archive: archive,
            entryLookup: entryLookup,
            metadata: metadata,
            pages: pages,
            toc: [],
            coverPageIndex: 0,
            fingerprint: fingerprint,
        )
    }
}

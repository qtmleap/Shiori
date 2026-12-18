import Foundation
import ImageIO
import SwiftSoup
import UIKit
import ZIPFoundation

public enum EPUBParserError: LocalizedError {
    case unreadableArchive
    case missingContainer
    case missingOPF
    case emptyBook

    public var errorDescription: String? {
        switch self {
        case .unreadableArchive: return ShioriL10n.text("EPUB / ZIP アーカイブを開けませんでした。")
        case .missingContainer: return ShioriL10n.text("EPUB の container.xml が見つかりませんでした。")
        case .missingOPF: return ShioriL10n.text("EPUB のパッケージ定義 (.opf) が読み込めませんでした。")
        case .emptyBook: return ShioriL10n.text("この書籍に表示可能なページが見つかりませんでした。")
        }
    }
}

public struct EPUBTOCEntry: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let title: String
    public let pageIndex: Int

    public init(title: String, pageIndex: Int) {
        self.title = title
        self.pageIndex = pageIndex
    }
}

public enum EPUBPageContent: Hashable, Sendable {
    case image(archivePath: String)
    case text(title: String?, body: String)
}

public struct EPUBPage: Identifiable, Hashable, Sendable {
    public let id: Int
    public let content: EPUBPageContent
    public let sourceHref: String?
    public let spreadHint: String?

    public init(id: Int, content: EPUBPageContent, sourceHref: String?, spreadHint: String?) {
        self.id = id
        self.content = content
        self.sourceHref = sourceHref
        self.spreadHint = spreadHint
    }
}

public struct EPUBMetadata: Sendable {
    public var title: String?
    public var author: String?
    public var language: String?
    public var pageProgressionDirection: ReadingDirection?
    public var isFixedLayout: Bool
    public var coverImagePath: String?

    public init(
        title: String? = nil,
        author: String? = nil,
        language: String? = nil,
        pageProgressionDirection: ReadingDirection? = nil,
        isFixedLayout: Bool = false,
        coverImagePath: String? = nil
    ) {
        self.title = title
        self.author = author
        self.language = language
        self.pageProgressionDirection = pageProgressionDirection
        self.isFixedLayout = isFixedLayout
        self.coverImagePath = coverImagePath
    }
}

/// Loaded EPUB (or CBZ/ZIP fallback) document backed by MIT-licensed `ZIPFoundation` and `SwiftSoup`.
public final class EPUBDocument {
    public let url: URL
    public let metadata: EPUBMetadata
    public let pages: [EPUBPage]
    public let toc: [EPUBTOCEntry]

    private let archive: Archive
    private let entryLookup: [String: Entry]
    private let imageCache = NSCache<NSNumber, UIImage>()
    private let thumbnailCache = NSCache<NSNumber, UIImage>()
    private let archiveLock = NSLock()
    private var widePagesCache: Set<Int> = []

    init(
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        metadata: EPUBMetadata,
        pages: [EPUBPage],
        toc: [EPUBTOCEntry]
    ) {
        self.url = url
        self.archive = archive
        self.entryLookup = entryLookup
        self.metadata = metadata
        self.pages = pages
        self.toc = toc
        self.imageCache.countLimit = 24
        self.thumbnailCache.countLimit = 80
    }

    public var pageCount: Int { pages.count }

    public var isImageBasedManga: Bool {
        pages.contains {
            if case .image = $0.content { return true }
            return false
        }
    }

    private func extractData(at archivePath: String) -> Data? {
        let normalized = EPUBParser.normalizePath(archivePath)
        guard let entry = entryLookup[normalized]
                ?? entryLookup[normalized.lowercased()] else {
            return nil
        }
        archiveLock.lock()
        defer { archiveLock.unlock() }
        var output = Data()
        output.reserveCapacity(Int(entry.uncompressedSize))
        do {
            _ = try archive.extract(entry) { chunk in
                output.append(chunk)
            }
            return output
        } catch {
            return nil
        }
    }

    public func coverImage() -> UIImage? {
        if let coverPath = metadata.coverImagePath,
           let data = extractData(at: coverPath),
           let image = UIImage(data: data) {
            return image
        }
        return pageImage(at: 0)
    }

    public func cachedPageImage(at index: Int) -> UIImage? {
        guard pages.indices.contains(index) else { return nil }
        return imageCache.object(forKey: NSNumber(value: index))
    }

    public func prefetchPages(around index: Int, radius: Int = 2) {
        let lower = max(0, index - 1)
        let upper = min(pages.count - 1, index + radius)
        guard lower <= upper else { return }
        let targets = Array(lower...upper).filter { imageCache.object(forKey: NSNumber(value: $0)) == nil }
        guard !targets.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            for idx in targets {
                _ = self.pageImage(at: idx)
            }
        }
    }

    public func pageImage(at index: Int) -> UIImage? {
        guard pages.indices.contains(index) else { return nil }
        if let cached = imageCache.object(forKey: NSNumber(value: index)) {
            return cached
        }
        guard case .image(let archivePath) = pages[index].content,
              let data = extractData(at: archivePath),
              let image = UIImage(data: data) else {
            return nil
        }
        imageCache.setObject(image, forKey: NSNumber(value: index))
        if image.size.width > image.size.height * 1.18 {
            archiveLock.lock()
            widePagesCache.insert(index)
            archiveLock.unlock()
        }
        return image
    }

    public func thumbnailImage(at index: Int, maxDimension: CGFloat = 240) -> UIImage? {
        guard pages.indices.contains(index) else { return nil }
        if let cached = thumbnailCache.object(forKey: NSNumber(value: index)) {
            return cached
        }
        guard let full = pageImage(at: index) else { return nil }
        let scale = min(maxDimension / max(full.size.width, 1), maxDimension / max(full.size.height, 1), 1.0)
        let targetSize = CGSize(width: max(1, full.size.width * scale), height: max(1, full.size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let thumb = renderer.image { _ in
            full.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        thumbnailCache.setObject(thumb, forKey: NSNumber(value: index))
        return thumb
    }

    public func detectWidePageIndices() -> Set<Int> {
        var result = Set<Int>()
        for page in pages {
            if let hint = page.spreadHint, hint.contains("center") {
                result.insert(page.id)
                continue
            }
            guard case .image(let archivePath) = page.content,
                  let data = extractData(at: archivePath),
                  let size = Self.fastImageSize(from: data) else {
                continue
            }
            if size.width > size.height * 1.18 {
                result.insert(page.id)
            }
        }
        archiveLock.lock()
        widePagesCache.formUnion(result)
        archiveLock.unlock()
        return result
    }

    public func chapterTitle(forPage index: Int) -> String? {
        var current: String?
        for entry in toc.sorted(by: { $0.pageIndex < $1.pageIndex }) {
            if entry.pageIndex <= index {
                current = entry.title
            } else {
                break
            }
        }
        return current
    }

    private static func fastImageSize(from data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = props[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0 else {
            return nil
        }
        return CGSize(width: width, height: height)
    }
}

/// EPUB 2/3 & image-archive parser powered by `ZIPFoundation` (MIT) and `SwiftSoup` (MIT).
public enum EPUBParser {
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "heic"]
    private static let documentCache: NSCache<NSString, EPUBDocument> = {
        let cache = NSCache<NSString, EPUBDocument>()
        cache.countLimit = 4
        return cache
    }()

    /// Opens an EPUB with an in-memory cache (up to 4 recently read books) so reopening skips ZIP/XHTML re-parsing.
    public static func openCached(url: URL) throws -> EPUBDocument {
        let key = url.standardizedFileURL.path as NSString
        if let cached = documentCache.object(forKey: key) {
            return cached
        }
        let doc = try open(url: url)
        documentCache.setObject(doc, forKey: key)
        return doc
    }

    public static func clearDocumentCache() {
        documentCache.removeAllObjects()
    }

    public static func open(url: URL) throws -> EPUBDocument {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw EPUBParserError.unreadableArchive
        }

        var entryLookup: [String: Entry] = [:]
        var allPaths: [String] = []
        for entry in archive where entry.type == .file {
            let norm = normalizePath(entry.path)
            entryLookup[norm] = entry
            entryLookup[norm.lowercased()] = entry
            allPaths.append(norm)
        }

        if entryLookup["META-INF/container.xml"] != nil || entryLookup["meta-inf/container.xml"] != nil {
            return try parseEPUB(url: url, archive: archive, entryLookup: entryLookup, allPaths: allPaths)
        } else {
            return try parseImageArchiveFallback(url: url, archive: archive, entryLookup: entryLookup, allPaths: allPaths)
        }
    }

    private static func extractString(from archive: Archive, lookup: [String: Entry], path: String) -> String? {
        let norm = normalizePath(path)
        guard let entry = lookup[norm] ?? lookup[norm.lowercased()] else { return nil }
        var data = Data()
        data.reserveCapacity(Int(entry.uncompressedSize))
        guard (try? archive.extract(entry) { data.append($0) }) != nil else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
    }

    private static func parseEPUB(
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        allPaths: [String]
    ) throws -> EPUBDocument {
        // 1. META-INF/container.xml via SwiftSoup XML parser
        guard let containerXML = extractString(from: archive, lookup: entryLookup, path: "META-INF/container.xml"),
              let containerDoc = try? SwiftSoup.parse(containerXML, "", Parser.xmlParser()),
              let opfRawPath = try? containerDoc.select("rootfile[full-path]").first()?.attr("full-path"),
              !opfRawPath.isEmpty else {
            throw EPUBParserError.missingContainer
        }

        let normalizedOPF = normalizePath(opfRawPath)
        guard let opfXML = extractString(from: archive, lookup: entryLookup, path: normalizedOPF),
              let opfDoc = try? SwiftSoup.parse(opfXML, "", Parser.xmlParser()) else {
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
                    (property == "rendition:layout" && text == "pre-paginated") {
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
                    properties: (try? el.attr("properties")) ?? ""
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
                        spreadHint: spreadHint?.isEmpty == true ? nil : spreadHint
                    ))
                    continue
                }

                guard let htmlString = extractString(from: archive, lookup: entryLookup, path: resolvedPath) else {
                    continue
                }
                let xmlDoc = try? SwiftSoup.parse(htmlString, "", Parser.xmlParser())
                let htmlDoc = try? SwiftSoup.parse(htmlString)

                let xhtmlDir = (resolvedPath as NSString).deletingLastPathComponent
                var imageRefs = xmlDoc.map { extractImageSources(from: $0) } ?? []
                if imageRefs.isEmpty, let htmlDoc {
                    imageRefs = extractImageSources(from: htmlDoc)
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
                            spreadHint: spreadHint?.isEmpty == true ? nil : spreadHint
                        ))
                    }
                } else if let htmlDoc {
                    let bodyText = (try? htmlDoc.body()?.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !bodyText.isEmpty {
                        let heading = (try? htmlDoc.select("h1, h2, title").first()?.text())
                        pages.append(EPUBPage(
                            id: pages.count,
                            content: .text(title: heading, body: bodyText),
                            sourceHref: resolvedPath,
                            spreadHint: spreadHint?.isEmpty == true ? nil : spreadHint
                        ))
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
               let links = try? navDoc.select("nav a[href], a[href]").array() {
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
               let navPoints = try? ncxDoc.select("navPoint").array() {
                let ncxDir = (ncxPath as NSString).deletingLastPathComponent
                for point in navPoints {
                    guard let label = try? point.select("navLabel > text").first()?.text().trimmingCharacters(in: .whitespacesAndNewlines),
                          let src = try? point.select("content[src]").first()?.attr("src"),
                          !label.isEmpty else { continue }
                    let target = resolveRelative(src, baseDir: ncxDir)
                    if let pageIdx = hrefToFirstPage[target] {
                        tocEntries.append(EPUBTOCEntry(title: label, pageIndex: pageIdx))
                    }
                }
            }
        }

        if coverPath == nil, case .image(let firstImg) = pages.first?.content {
            coverPath = firstImg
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
            coverImagePath: coverPath
        )

        return EPUBDocument(
            url: url,
            archive: archive,
            entryLookup: entryLookup,
            metadata: metadata,
            pages: pages,
            toc: tocEntries
        )
    }

    private static func parseImageArchiveFallback(
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        allPaths: [String]
    ) throws -> EPUBDocument {
        let imagePaths = allPaths
            .filter { isImagePath($0) && !$0.lowercased().contains("__macosx") && !($0 as NSString).lastPathComponent.hasPrefix(".") }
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
            coverImagePath: imagePaths.first
        )
        return EPUBDocument(
            url: url,
            archive: archive,
            entryLookup: entryLookup,
            metadata: metadata,
            pages: pages,
            toc: []
        )
    }

    private static func extractImageSources(from doc: Document) -> [String] {
        var results: [String] = []
        guard let nodes = try? doc.select("img, image").array() else {
            return []
        }
        for node in nodes {
            if let attrs = node.getAttributes() {
                for attr in attrs {
                    let key = attr.getKey().lowercased()
                    if key == "src" || key == "href" || key.hasSuffix(":href") {
                        let val = attr.getValue().trimmingCharacters(in: .whitespacesAndNewlines)
                        if !val.isEmpty && !val.hasPrefix("data:") {
                            results.append(val)
                            break
                        }
                    }
                }
            }
        }
        return results
    }

    private static func resolveRelative(_ href: String, baseDir: String) -> String {
        let stripped = href.components(separatedBy: "#").first ?? href
        let decoded = stripped.removingPercentEncoding ?? stripped
        if baseDir.isEmpty {
            return normalizePath(decoded)
        }
        return normalizePath("\(baseDir)/\(decoded)")
    }

    private static func isImagePath(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    public static func normalizePath(_ path: String) -> String {
        var cleaned = path.replacingOccurrences(of: "\\", with: "/")
        while cleaned.hasPrefix("./") { cleaned.removeFirst(2) }
        while cleaned.hasPrefix("/") { cleaned.removeFirst() }
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: true)
        var resolved: [Substring] = []
        for part in parts {
            if part == "." { continue }
            if part == ".." {
                if !resolved.isEmpty { resolved.removeLast() }
            } else {
                resolved.append(part)
            }
        }
        return resolved.joined(separator: "/")
    }
}

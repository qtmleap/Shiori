@testable import ShioriCore
import UIKit
import XCTest

/// Builds small EPUB archives entry by entry.
enum EPUBFixtures {
    typealias Entry = (path: String, data: Data)

    static func text(_ path: String, _ content: String) -> Entry {
        (path, Data(content.utf8))
    }

    static func container(opf: String = "OEBPS/content.opf") -> Entry {
        text("META-INF/container.xml", """
        <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles>
        <rootfile full-path="\(opf)" media-type="application/oebps-package+xml"/></rootfiles></container>
        """)
    }

    static func opf(
        _ path: String = "OEBPS/content.opf",
        metadata: String = "",
        manifest: String,
        spine: String,
    ) -> Entry {
        text(path, """
        <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" version="3.0">
        <metadata>\(metadata)</metadata><manifest>\(manifest)</manifest><spine>\(spine)</spine></package>
        """)
    }

    static func item(
        _ id: String,
        _ href: String,
        _ type: String = "application/xhtml+xml",
        _ properties: String = "",
    ) -> String {
        let extra = properties.isEmpty ? "" : " properties=\"\(properties)\""
        return "<item id=\"\(id)\" href=\"\(href)\" media-type=\"\(type)\"\(extra)/>"
    }

    static func page(_ path: String, _ body: String) -> Entry {
        text(path, "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>t</title></head><body>\(body)</body></html>")
    }

    /// The pixel width identifies the image after decoding.
    static func image(_ path: String, width: Int = 40) -> Entry {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: 60)
        return (path, UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        })
    }
}

extension XCTestCase {
    /// Writes the archive to its own temporary directory, removed after the test.
    func writeArchive(_ entries: [EPUBFixtures.Entry], named name: String = "book.epub") throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try DownloadFixtures.zip(entries).write(to: url)
        return url
    }

    func openArchive(_ entries: [EPUBFixtures.Entry]) throws -> EPUBDocument {
        try EPUBParser.open(url: writeArchive(entries), persistMeta: false)
    }
}

extension EPUBDocument {
    var imagePaths: [String] {
        pages.compactMap { page in
            guard case let .image(path) = page.content else { return nil }
            return path
        }
    }
}

import Foundation
import ZIPFoundation

/// Writes the parts that every bundled sample EPUB has in common.
struct SampleEPUBWriter {
    private let archive: Archive

    init(url: URL) throws {
        archive = try Archive(url: url, accessMode: .create)
        // Must be first and uncompressed per EPUB spec.
        try add("application/epub+zip", at: "mimetype", compress: false)
        try add("""
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/package.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """, at: "META-INF/container.xml")
    }

    func add(_ text: String, at path: String, compress: Bool = true) throws {
        try add(Data(text.utf8), at: path, compress: compress)
    }

    func add(_ data: Data, at path: String, compress: Bool = true) throws {
        try archive.addEntry(
            with: path,
            type: .file,
            uncompressedSize: Int64(data.count),
            compressionMethod: compress ? .deflate : .none,
            provider: { position, size in
                let start = Int(position)
                let end = min(start + size, data.count)
                return data.subdata(in: start ..< end)
            },
        )
    }

    /// Writes the table of contents and the package document. `metadata`, `manifest`, `spine` and `navigation` are
    /// ready-made elements.
    func finish(
        spec: SampleEPUBGenerator.SampleSpec,
        metadata: String,
        manifest: [String],
        spine: [String],
        navigation: [String],
    ) throws {
        try add("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="ja">
        <head><meta charset="UTF-8"/><title>目次</title></head>
        <body>
          <nav epub:type="toc">
            <h1>目次</h1>
            <ol>
        \(navigation.joined(separator: "\n"))
            </ol>
          </nav>
        </body>
        </html>
        """, at: "OEBPS/nav.xhtml")
        try add("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId" xml:lang="ja">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="BookId">urn:uuid:\(UUID().uuidString)</dc:identifier>
            <dc:title>\(spec.title)</dc:title>
            <dc:creator>\(spec.author)</dc:creator>
            <dc:language>ja</dc:language>
        \(metadata)
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        \(manifest.joined(separator: "\n"))
          </manifest>
          <spine page-progression-direction="rtl">
        \(spine.joined(separator: "\n"))
          </spine>
        </package>
        """, at: "OEBPS/package.opf")
    }
}

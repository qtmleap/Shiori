@testable import Shiori
import ShioriCore
import XCTest

@MainActor
extension ShioriTests {
    private func file(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }

    func testOnlyReadableBookFilesAreRoutedToTheImport() throws {
        for name in ["a.epub", "b.CBZ", "c.Zip", "d.PDF", "日本語 第1巻.epub"] {
            XCTAssertEqual(IncomingFileRoute(url: file(name)), .importBook, name)
        }
        XCTAssertEqual(IncomingFileRoute(url: file("a.CBR")), .unsupported(fileExtension: "cbr"))
        XCTAssertEqual(IncomingFileRoute(url: file("noextension")), .unsupported(fileExtension: ""))
        for text in ["https://example.com/a.epub", "shiori://open/a.epub"] {
            XCTAssertEqual(try IncomingFileRoute(url: XCTUnwrap(URL(string: text))), .ignore, text)
        }
    }

    func testOnlyFilesDirectlyInTheInboxAreTemporaryCopies() {
        let documents = file("documents-\(UUID().uuidString)")
        func isInboxCopy(_ path: String) -> Bool {
            IncomingFileRoute.isInboxCopy(documents.appendingPathComponent(path), documentsDirectory: documents)
        }
        XCTAssertTrue(isInboxCopy("Inbox/a.epub"))
        XCTAssertFalse(isInboxCopy("a.epub"))
        XCTAssertFalse(isInboxCopy("Inbox/nested/a.epub"))
        XCTAssertFalse(isInboxCopy("Inbox/../a.epub"))
        XCTAssertFalse(IncomingFileRoute.isInboxCopy(file("Inbox/a.epub"), documentsDirectory: documents))
    }

    func testFilesArrivingTogetherAreImportedInOrderAndReportedOnce() async throws {
        let importer = IncomingBookImporter()
        var received: [[String]] = []
        var summaries: [LocalImportSummary] = []
        var unsupported: [String] = []
        func receive(_ name: String) {
            importer.receive(
                file(name),
                importBooks: { urls in
                    received.append(urls.map(\.lastPathComponent))
                    await Task.yield()
                    let name = urls[0].lastPathComponent
                    return name == "broken.epub"
                        ? LocalImportSummary(imported: [], firstErrorMessage: "broken")
                        : LocalImportSummary(imported: [MangaItem(id: name, title: name)], firstErrorMessage: nil)
                },
                reportUnsupported: { unsupported.append($0) },
                onFinish: { summaries.append($0) },
            )
        }
        receive("a.epub")
        receive("broken.epub")
        receive("b.cbz")
        receive("c.cbr")
        XCTAssertTrue(importer.isImporting)
        XCTAssertEqual(unsupported, [UnsupportedFormatFeedback.message(forExtension: "cbr")])

        try await waitUntil("import") { !importer.isImporting }
        XCTAssertEqual(received, [["a.epub"], ["broken.epub"], ["b.cbz"]])
        XCTAssertEqual(summaries.map { $0.imported.map(\.id) }, [["a.epub", "b.cbz"]])
        XCTAssertEqual(summaries.first?.firstErrorMessage, "broken")
    }

    func testAnIncomingBookReachesTheLibraryAndTheUserIsTold() async throws {
        let directory = file("incoming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.epub")
        try SampleEPUBGenerator.generateEPUB(spec: SampleEPUBGenerator.defaultSamples[0], at: source)
        let books = directory.appendingPathComponent("books", isDirectory: true)
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(restorePersistedSession: false),
            downloadManager: DownloadManager(booksDirectory: books),
            inMemoryStore: true,
        )
        let toasts = AppToastCenter()
        let importer = IncomingBookImporter()
        importer.receive(
            source,
            importBooks: { await store.importLocalBooks(from: $0) },
            reportUnsupported: { XCTFail($0) },
            onFinish: { store.reportImport($0, to: toasts) },
        )
        try await waitUntil("import") { !importer.isImporting }

        XCTAssertEqual(store.books.filter { $0.source == .local }.count, 1)
        XCTAssertEqual(toasts.toast?.isError, false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "Another app's file is left alone")
    }

    func testTheAppDeclaresTheFilesItCanOpen() throws {
        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]])
        let identifiers = Set(types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] })
        XCTAssertTrue(identifiers.isSuperset(of: [
            "org.idpf.epub-container", "public.cbz", "public.zip-archive", "com.adobe.pdf",
        ]))
        for type in LocalBookImportTypes.allowedContentTypes {
            XCTAssertTrue(identifiers.contains(type.identifier), type.identifier)
        }
    }
}

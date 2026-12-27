import os
@testable import ShioriCore
import UIKit
import XCTest
import ZIPFoundation

extension Result where Success == URL, Failure == Error {
    var validationError: DownloadValidationError? {
        guard case let .failure(error) = self else { return nil }
        return error as? DownloadValidationError
    }
}

/// Drives a real `DownloadManager` against a stubbed `URLProtocol`.
@MainActor
final class DownloadHarness {
    let temporaryDirectory: URL
    let booksDirectory: URL
    let manager: DownloadManager
    /// Shared by all managers of the harness; `nil` = in memory only.
    let ledgerURL: URL?
    /// Never reads or writes the real `UserDefaults` / Keychain.
    let client = JellyfinClient(restorePersistedSession: false)
    let bookId = UUID().uuidString
    private let itemId = UUID().uuidString

    var item: MangaItem {
        MangaItem(id: bookId, title: "Book", source: .jellyfin, jellyfinItemId: itemId)
    }

    var progress: BookDownloadProgress {
        manager.progress(for: item)
    }

    init(persistsLedger: Bool = false) throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("download-validation-\(UUID().uuidString)", isDirectory: true)
        booksDirectory = temporaryDirectory.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
        ledgerURL = persistsLedger ? temporaryDirectory.appendingPathComponent("ledger.json") : nil
        manager = Self.makeManager(booksDirectory: booksDirectory, ledgerURL: ledgerURL)
        let session = JellyfinServerSession(
            serverURL: "http://jellyfin.test",
            serverName: "Test",
            serverId: "server",
            userId: "user",
            username: "reader",
            deviceId: client.deviceId,
        )
        try client.saveSession(session, token: "token")
    }

    private static func makeManager(booksDirectory: URL, ledgerURL: URL?) -> DownloadManager {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDownloadProtocol.self]
        return DownloadManager(booksDirectory: booksDirectory, sessionConfiguration: configuration, ledgerURL: ledgerURL)
    }

    /// The manager of the next launch: same files and ledger, nothing in memory.
    func relaunchedManager() -> DownloadManager {
        Self.makeManager(booksDirectory: booksDirectory, ledgerURL: ledgerURL)
    }

    func tearDown() {
        manager.cancelDownload(bookId: bookId)
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    func stub(status: Int = 200, body: Data, itemId: String? = nil) {
        StubDownloadProtocol.register(.init(status: status, body: body), itemId: itemId ?? self.itemId)
    }

    func start(
        status: Int = 200,
        body: Data,
        quality: DownloadQuality = .original,
        onComplete: @escaping (Result<URL, Error>) -> Void,
    ) {
        stub(status: status, body: body)
        manager.startDownload(item: item, jellyfinClient: client, quality: quality, onComplete: onComplete)
    }

    func download(status: Int = 200, body: Data, quality: DownloadQuality = .original) async -> Result<URL, Error> {
        await withCheckedContinuation { continuation in
            start(status: status, body: body, quality: quality) { continuation.resume(returning: $0) }
        }
    }

    /// Includes hidden files, so leftover replacement siblings are caught.
    func directoryContents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: booksDirectory.path).sorted()
    }

    func writeTemporaryFile(_ data: Data) throws -> URL {
        let url = temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        try data.write(to: url)
        return url
    }
}

private final class StubDownloadProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let body: Data
    }

    private static let stubs = OSAllocatedUnfairLock(initialState: [String: Stub]())

    static func register(_ stub: Stub, itemId: String) {
        stubs.withLock { $0[itemId] = stub }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let itemId = url.pathComponents.dropLast().last,
              let stub = Self.stubs.withLock({ $0[itemId] }),
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: stub.status,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Length": "\(stub.body.count)"],
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Holds the first metadata extraction until released.
final class ExtractionGate: Sendable {
    let release = DispatchSemaphore(value: 0)
    private let state = OSAllocatedUnfairLock(initialState: (started: 0, finished: 0))

    var started: Int {
        state.withLock { $0.started }
    }

    var finished: Int {
        state.withLock { $0.finished }
    }

    /// Reads first, so the held result describes the file as it was before the test changes it.
    func read(_ url: URL) -> DownloadedBookInfo? {
        let info = DownloadedBookInfo.read(from: url)
        let isFirst = state.withLock { state in
            state.started += 1
            return state.started == 1
        }
        if isFirst {
            _ = release.wait(timeout: .now() + 10)
        }
        state.withLock { $0.finished += 1 }
        return info
    }
}

/// Holds the first validation until released, so a newer attempt can overtake it.
final class ValidationGate: Sendable {
    private struct State {
        var calls = 0
        var firstURL: URL?
        var firstSawCancellation: Bool?
    }

    let release = DispatchSemaphore(value: 0)
    private let state = OSAllocatedUnfairLock(initialState: State())

    var firstURL: URL? {
        state.withLock { $0.firstURL }
    }

    var firstSawCancellation: Bool? {
        state.withLock { $0.firstSawCancellation }
    }

    func validate(_ url: URL) throws -> ValidatedBookMetadata {
        let isFirst = state.withLock { state in
            state.calls += 1
            if state.calls == 1 {
                state.firstURL = url
            }
            return state.calls == 1
        }
        if isFirst {
            _ = release.wait(timeout: .now() + 10)
            let cancelled = Task.isCancelled
            state.withLock { $0.firstSawCancellation = cancelled }
        }
        return try DownloadValidator.validateBookFile(at: url)
    }
}

extension URL {
    /// Read through a new instance, because a `URL` caches its resource values.
    var isExcludedFromBackup: Bool? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
    }
}

extension StagedDownload {
    /// A finished transfer, as the session delegate leaves it.
    static func make(_ body: Data) throws -> StagedDownload {
        try createDirectory()
        let url = temporaryURL()
        try body.write(to: url)
        return StagedDownload(url: url, size: Int64(body.count))
    }
}

enum DownloadFixtures {
    static func png(_ color: UIColor) -> Data {
        let size = CGSize(width: 40, height: 60)
        return UIGraphicsImageRenderer(size: size).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    static func cbz(_ color: UIColor, pages: Int = 2) throws -> Data {
        let image = png(color)
        return try zip((1 ... pages).map { ("00\($0).png", image) })
    }

    /// A page that lossless PNG stores badly and every lossy encoder well: a gradient with faint, reproducible noise.
    /// Drawn pixel by pixel, because an image renderer would scale it to the screen of the device.
    static func grainyPNG(width: Int = 640, height: Int = 960) throws -> Data {
        var noise: UInt32 = 1
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0 ..< height {
            for x in 0 ..< width {
                noise = noise &* 1_664_525 &+ 1_013_904_223
                let value = UInt8(40 + 160 * (x + y) / (width + height) + Int(noise >> 24) % 16)
                let offset = (y * width + x) * 4
                for channel in 0 ..< 3 {
                    pixels[offset + channel] = value
                }
            }
        }
        let image = pixels.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
            )?.makeImage()
        }
        return try XCTUnwrap(XCTUnwrap(image.map { UIImage(cgImage: $0) }).pngData())
    }

    /// An illustrated novel: an image cover followed by two text chapters.
    static func illustratedNovel() throws -> Data {
        let opf = """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata/><manifest>
        <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>
        <item id="img" href="cover.png" media-type="image/png" properties="cover-image"/>
        <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
        <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
        </manifest><spine><itemref idref="cover"/><itemref idref="c1"/><itemref idref="c2"/></spine></package>
        """
        let container = """
        <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles>
        <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """
        func page(_ body: String) -> Data {
            Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>t</title></head><body>\(body)</body></html>".utf8)
        }
        let chapter = String(repeating: "<p>It was a bright cold day in April, and the clocks were striking.</p>", count: 20)
        return try zip([
            ("META-INF/container.xml", Data(container.utf8)),
            ("content.opf", Data(opf.utf8)),
            ("cover.xhtml", page("<img src=\"cover.png\"/>")),
            ("cover.png", png(.red)),
            ("c1.xhtml", page(chapter)),
            ("c2.xhtml", page(chapter)),
        ])
    }

    static func zip(_ entries: [(path: String, data: Data)]) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: url) }
        // Scoped so the archive is closed (and flushed) before reading it back.
        do {
            let archive = try Archive(url: url, accessMode: .create)
            for entry in entries {
                try archive.addEntry(
                    with: entry.path,
                    type: .file,
                    uncompressedSize: Int64(entry.data.count),
                    compressionMethod: .none,
                    provider: { position, size in
                        let start = Int(position)
                        return entry.data.subdata(in: start ..< min(start + size, entry.data.count))
                    },
                )
            }
        }
        return try Data(contentsOf: url)
    }
}

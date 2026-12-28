import Foundation

public enum DownloadValidationError: LocalizedError, Equatable, Sendable {
    case httpStatus(Int)
    case emptyFile
    case invalidArchive(String)
    case emptyBook
    /// The server sent the request on to another host.
    case crossOriginRedirect

    public var errorDescription: String? {
        switch self {
            case let .httpStatus(code): ShioriL10n.text("サーバーとの通信に失敗しました (HTTP \(code))。")
            case .emptyFile: ShioriL10n.text("ダウンロードしたファイルが空です。")
            case let .invalidArchive(reason): ShioriL10n.text("ダウンロードしたファイルを読み込めませんでした: \(reason)")
            case .emptyBook: ShioriL10n.text("この書籍に表示可能なページが見つかりませんでした。")
            case .crossOriginRedirect: ShioriL10n.text("サーバーが別のホストへ転送したため、ダウンロードを中止しました。")
        }
    }
}

public struct ValidatedBookMetadata: Sendable, Equatable {
    public let sizeBytes: Int64
    public let pageCount: Int
    public let direction: ReadingDirection?
    public let isImageBook: Bool
}

/// Rejects a downloaded file before it can replace a readable local copy.
public enum DownloadValidator {
    private static let maxProbedPages = 8

    /// `http` / `https` requests must end in a 2xx `HTTPURLResponse` from the requested origin; other schemes are not
    /// checked.
    public static func validateHTTPResponse(_ response: URLResponse?, requestURL: URL?) throws {
        let scheme = (requestURL ?? response?.url)?.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else { return }
        guard let http = response as? HTTPURLResponse else {
            throw DownloadValidationError.invalidArchive(ShioriL10n.text("サーバー応答の解析に失敗しました。"))
        }
        if let requestURL, !SameOriginPolicy.isSameOrigin(http.url, requestURL) {
            throw DownloadValidationError.crossOriginRedirect
        }
        guard (200 ... 299).contains(http.statusCode) else {
            throw DownloadValidationError.httpStatus(http.statusCode)
        }
    }

    /// Accepts everything `EPUBParser` can open: EPUBs, image archives and PDFs, told apart by their content.
    /// Blocking (parsing and image decoding): call off the main thread.
    public static func validateBookFile(at tempURL: URL) throws -> ValidatedBookMetadata {
        let sizeBytes = byteCount(of: tempURL)
        guard sizeBytes > 0 else { throw DownloadValidationError.emptyFile }
        try Task.checkCancellation()

        let document = try openDocument(at: tempURL)
        guard document.pageCount > 0 else { throw DownloadValidationError.emptyBook }

        let readable = try hasReadablePage(in: document)
        // A cancelled decode returns `nil`, which must not be reported as an unreadable book.
        try Task.checkCancellation()
        guard readable else {
            guard document.isImageBasedManga else { throw DownloadValidationError.emptyBook }
            throw DownloadValidationError.invalidArchive(ShioriL10n.text("書籍内の画像を読み込めませんでした。"))
        }
        return ValidatedBookMetadata(
            sizeBytes: sizeBytes,
            pageCount: document.pageCount,
            direction: document.metadata.pageProgressionDirection,
            isImageBook: document.isImageOnly,
        )
    }

    /// Reads through `FileManager` because `URL.resourceValues` may return a value cached on the `URL` instance.
    static func byteCount(of url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func openDocument(at url: URL) throws -> EPUBDocument {
        do {
            return try EPUBParser.open(url: url, persistMeta: false)
        } catch EPUBParserError.emptyBook {
            throw DownloadValidationError.emptyBook
        } catch {
            throw DownloadValidationError.invalidArchive(error.localizedDescription)
        }
    }

    /// Stops at the first readable page, so a blank or broken cover does not reject an otherwise good book.
    private static func hasReadablePage(in document: EPUBDocument) throws -> Bool {
        for index in 0 ..< min(document.pageCount, maxProbedPages) {
            try Task.checkCancellation()
            switch document.pages[index].content {
                case .image:
                    if document.thumbnailImage(at: index, maxDimension: 64) != nil {
                        return true
                    }
                case let .text(title, body, _):
                    let text = (title ?? "") + body
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return true
                    }
            }
        }
        return false
    }
}

// MARK: - Download pipeline support

/// Identifies one `startDownload` call, so callbacks from a cancelled or superseded attempt are ignored.
struct DownloadAttempt: Sendable, Equatable {
    let bookId: String
    let token: UUID
}

/// A response body moved out of `URLSession`'s short-lived location into a temporary file we own.
struct StagedDownload: Sendable {
    let url: URL
    let size: Int64

    /// Holds nothing but files of unfinished downloads. Not the temporary directory, which the system may empty while the
    /// app is not running; excluded from backups instead.
    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Shiori/StagedDownloads", isDirectory: true)
    }

    static func createDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        FileManager.default.excludeFromBackup(directory)
    }

    static func temporaryURL(suffix: String = "") -> URL {
        directory.appendingPathComponent("\(UUID().uuidString)\(suffix).epub")
    }

    /// Names the attempt, so the file can be found again when the app ends before the ledger refers to it. Still unique: a
    /// transfer the system delivers twice must not replace a file that is already being processed.
    static func url(for token: UUID) -> URL {
        directory.appendingPathComponent("\(namePrefix(for: token))\(UUID().uuidString).epub")
    }

    static func namePrefix(for token: UUID) -> String {
        "transfer-\(token.uuidString)-"
    }

    /// Must run synchronously inside `didFinishDownloadingTo`, before the system deletes `location`.
    /// Error bodies (non-2xx) are never copied. `token`: the attempt the file belongs to, if known.
    static func stage(
        _ location: URL,
        response: URLResponse?,
        requestURL: URL?,
        token: UUID? = nil,
    ) throws -> StagedDownload {
        try DownloadValidator.validateHTTPResponse(response, requestURL: requestURL)
        try createDirectory()
        let tempCopy = token.map(url(for:)) ?? temporaryURL()
        try FileManager.default.moveItem(at: location, to: tempCopy)
        let size = DownloadValidator.byteCount(of: tempCopy)
        guard size > 0 else {
            try? FileManager.default.removeItem(at: tempCopy)
            throw DownloadValidationError.emptyFile
        }
        return StagedDownload(url: tempCopy, size: size)
    }
}

/// A file that is ready to be installed.
struct ProcessedDownload: Sendable, Equatable {
    let url: URL
    let size: Int64
    /// `.original` unless `url` really is a re-compressed copy.
    let appliedQuality: DownloadQuality
}

/// Validation and optional re-compression of one staged file, run on a detached task.
struct DownloadProcessingJob: Sendable {
    let staged: StagedDownload
    let quality: DownloadQuality
    let displayProfile: DeviceDisplayProfile?
    let validate: @Sendable (URL) throws -> ValidatedBookMetadata
    let compressedURL = StagedDownload.temporaryURL(suffix: "-opt")

    /// Returns the file to install: the compressed copy only when it is smaller and also passes validation.
    func run(onProgress: @escaping @Sendable (Double) -> Void) throws -> ProcessedDownload {
        let original = ProcessedDownload(url: staged.url, size: staged.size, appliedQuality: .original)
        try Task.checkCancellation()
        _ = try validate(staged.url)
        try Task.checkCancellation()
        // There are no image files to re-encode in a PDF.
        guard quality != .original, !PDFDocumentReader.isPDF(at: staged.url) else { return original }
        do {
            let result = try EPUBCompressor.compress(
                inputURL: staged.url,
                outputURL: compressedURL,
                quality: quality,
                displayProfile: displayProfile,
                onProgress: onProgress,
            )
            try Task.checkCancellation()
            guard result.compressedBytes > 0, result.compressedBytes < staged.size else { return original }
            _ = try validate(compressedURL)
            return ProcessedDownload(url: compressedURL, size: result.compressedBytes, appliedQuality: quality)
        } catch {
            // Fall back to the validated original so downloads never fail on odd archives (unless cancelled).
            try Task.checkCancellation()
            return original
        }
    }

    /// Safe after installation too: the installed file has already been moved away.
    func discardTemporaryFiles() {
        try? FileManager.default.removeItem(at: staged.url)
        try? FileManager.default.removeItem(at: compressedURL)
    }
}

struct DownloadCommitContext: Sendable {
    let bookId: String
    let sourceURL: URL
    let size: Int64
    let appliedQuality: DownloadQuality

    /// Moves `sourceURL` to `destination`. An existing file is swapped atomically through a hidden sibling on the
    /// same volume, so it stays intact if anything fails.
    func install(at destination: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: destination.path) else {
            try fileManager.moveItem(at: sourceURL, to: destination)
            return
        }
        let sibling = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(bookId).\(UUID().uuidString).tmp")
        do {
            try fileManager.moveItem(at: sourceURL, to: sibling)
            // New metadata only: the parser cache fingerprints files by inode, size and modification date.
            _ = try fileManager.replaceItemAt(destination, withItemAt: sibling, options: .usingNewMetadataOnly)
        } catch {
            try? fileManager.removeItem(at: sibling)
            throw error
        }
    }
}

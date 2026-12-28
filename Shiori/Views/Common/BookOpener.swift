import Foundation
import ShioriCore
import SwiftUI

/// The one way to open a book: shows the reader when the file is there, otherwise downloads it first and opens it at
/// the requested position once it arrived. Every failure ends in a toast.
@Observable
@MainActor
final class BookOpener {
    /// A book that opens as soon as its download is finished. Only the latest tap is remembered.
    struct PendingBookOpen: Equatable {
        let bookId: String
        let page: Int?
        let chapterProgress: Double?
        let sourceID: String?
    }

    /// The open reader.
    var readerLaunch: ReaderLaunchRequest?
    @ObservationIgnored private(set) var pendingOpen: PendingBookOpen?
    /// Opened when the reader on screen has closed; replacing it directly would race with its dismissal.
    @ObservationIgnored private var nextVolumeId: String?
    @ObservationIgnored private var library: LibraryStore?
    @ObservationIgnored private var toasts: AppToastCenter?

    init(readerLaunch: ReaderLaunchRequest? = nil) {
        self.readerLaunch = readerLaunch
    }

    /// Starts following downloads. Keeps the previous listener: every window has its own opener.
    func attach(library: LibraryStore, toasts: AppToastCenter) {
        guard self.library == nil else { return }
        self.library = library
        self.toasts = toasts
        let previous = library.onDownloadEvent
        library.onDownloadEvent = { [weak self] event in
            previous?(event)
            self?.handle(event)
        }
    }

    // MARK: Opening

    func open(bookId: String, page: Int? = nil, chapterProgress: Double? = nil, sourceID: String? = nil) {
        guard let library else { return }
        // Never a copy the caller still holds: it can belong to a previous account or be deleted.
        guard let book = library.activeBook(id: bookId) else {
            toasts?.show(String(localized: "書籍ファイルが見つかりませんでした"), isError: true)
            return
        }
        let request = PendingBookOpen(bookId: bookId, page: page, chapterProgress: chapterProgress, sourceID: sourceID)
        if hasFile(book, in: library) {
            present(book, request)
        } else if book.source == .jellyfin {
            download(book, thenOpen: request, in: library)
        } else {
            toasts?.show(String(localized: "書籍ファイルが見つかりませんでした"), isError: true)
        }
    }

    private func hasFile(_ book: MangaItem, in library: LibraryStore) -> Bool {
        guard library.downloadManager.isDownloaded(book), let url = library.downloadManager.localURL(for: book) else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func present(_ book: MangaItem, _ request: PendingBookOpen) {
        pendingOpen = nil
        readerLaunch = ReaderLaunchRequest(
            book: book,
            initialPage: request.page,
            sourceID: request.sourceID ?? "",
            initialChapterProgress: request.chapterProgress,
        )
    }

    private func download(_ book: MangaItem, thenOpen request: PendingBookOpen, in library: LibraryStore) {
        // Nothing is fetched for a file the reader could not open anyway.
        guard book.isSupportedFormat else {
            toasts?.show(UnsupportedFormatFeedback.message(for: book), isError: true)
            return
        }
        guard !library.jellyfinClient.isAuthenticationExpired else {
            toasts?.show(SyncFeedback.authenticationExpiredMessage, isError: true)
            return
        }
        guard library.jellyfinClient.isConnected else {
            toasts?.show(String(localized: "Jellyfin サーバーに接続していません"), isError: true)
            return
        }
        pendingOpen = request
        if library.downloadManager.progress(for: book).isDownloading {
            toasts?.show(String(localized: "ダウンロード中…"))
        } else {
            library.downloadBook(book)
        }
    }

    // MARK: Downloads

    private func handle(_ event: BookDownloadEvent) {
        switch event {
            case let .completed(bookId, _):
                guard let request = pendingOpen, request.bookId == bookId else { return }
                pendingOpen = nil
                guard readerLaunch == nil, let book = library?.activeBook(id: bookId) else { return }
                present(book, request)
            case let .failed(bookId, message):
                if pendingOpen?.bookId == bookId {
                    pendingOpen = nil
                }
                toasts?.show(message, isError: true)
        }
    }

    /// Also forgets that the book was meant to open, so a later download does not open it unexpectedly.
    func cancelDownload(bookId: String) {
        if pendingOpen?.bookId == bookId {
            pendingOpen = nil
        }
        library?.downloadManager.cancelDownload(bookId: bookId)
    }

    // MARK: Reader

    /// Closes the reader and opens `book` afterwards (see `readerDidClose()`).
    func openAfterReader(_ book: MangaItem) {
        nextVolumeId = book.id
        readerLaunch = nil
    }

    func readerDidClose() {
        guard let bookId = nextVolumeId else { return }
        nextVolumeId = nil
        open(bookId: bookId)
    }

    /// The library switched to another account or was erased: closes a reader whose book is gone.
    func sessionDidChange() {
        pendingOpen = nil
        nextVolumeId = nil
        if let book = readerLaunch?.book, library?.activeBook(id: book.id) == nil {
            readerLaunch = nil
        }
    }
}

extension EnvironmentValues {
    @Entry var bookOpener: BookOpener?
}

import Foundation
import ShioriCore

/// Decides what happens with a URL the system hands to the app ("Open in", AirDrop, Mail, Files).
enum IncomingFileRoute: Equatable {
    case importBook
    /// A file Shiori cannot read, with its lowercased extension.
    case unsupported(fileExtension: String)
    /// Not a file.
    case ignore

    static let supportedExtensions: Set<String> = ["epub", "cbz", "zip", "pdf"]

    init(url: URL) {
        guard url.isFileURL else {
            self = .ignore
            return
        }
        let fileExtension = url.pathExtension.lowercased()
        self = Self.supportedExtensions.contains(fileExtension)
            ? .importBook
            : .unsupported(fileExtension: fileExtension)
    }

    /// `true` for the copy the system leaves in `Documents/Inbox`, which nobody else deletes.
    static func isInboxCopy(
        _ url: URL, documentsDirectory: URL = .documentsDirectory,
    ) -> Bool {
        let inbox = documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)
        let parent = url.deletingLastPathComponent()
        return parent.resolvingSymlinksInPath().standardizedFileURL.path
            == inbox.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

/// Imports the files other apps send. Several files arrive as separate URLs; they are imported one after another and
/// reported together.
@MainActor
final class IncomingBookImporter {
    typealias ImportBooks = @MainActor ([URL]) async -> LocalImportSummary

    private(set) var isImporting = false
    private var pending: [URL] = []

    /// - Parameters:
    ///   - importBooks: The validated library import.
    ///   - onFinish: Called once after the last waiting file, unless another call is already importing.
    func receive(
        _ url: URL,
        importBooks: @escaping ImportBooks,
        reportUnsupported: @MainActor (String) -> Void,
        onFinish: @escaping @MainActor (LocalImportSummary) -> Void,
    ) {
        switch IncomingFileRoute(url: url) {
            case .ignore:
                return
            case let .unsupported(fileExtension):
                removeInboxCopy(url)
                reportUnsupported(UnsupportedFormatFeedback.message(forExtension: fileExtension))
            case .importBook:
                pending.append(url)
                guard !isImporting else { return }
                isImporting = true
                Task {
                    let summary = await drain(importBooks)
                    isImporting = false
                    onFinish(summary)
                }
        }
    }

    private func drain(_ importBooks: ImportBooks) async -> LocalImportSummary {
        var imported: [MangaItem] = []
        var firstErrorMessage: String?
        while !pending.isEmpty {
            let url = pending.removeFirst()
            // Held from here on: the library may still be loading when a cold launch delivers the file.
            let didAccess = url.startAccessingSecurityScopedResource()
            let summary = await importBooks([url])
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
            removeInboxCopy(url)
            imported += summary.imported
            firstErrorMessage = firstErrorMessage ?? summary.firstErrorMessage
        }
        return LocalImportSummary(imported: imported, firstErrorMessage: firstErrorMessage)
    }

    private func removeInboxCopy(_ url: URL) {
        guard IncomingFileRoute.isInboxCopy(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

extension LibraryStore {
    /// Tells how an import by the user ended.
    func reportImport(_ summary: LocalImportSummary, to toasts: AppToastCenter?) {
        let result = PersistenceFeedback.importResult(
            count: summary.imported.count,
            firstError: summary.firstErrorMessage,
            writeError: persistenceWriteError,
        )
        toasts?.show(result.message, isError: result.isError)
    }
}

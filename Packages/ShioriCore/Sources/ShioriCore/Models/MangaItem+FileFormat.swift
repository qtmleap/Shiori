import Foundation

extension MangaItem {
    /// Book formats a Jellyfin library commonly holds that the reader cannot open.
    private static let unsupportedExtensions: Set<String> = [
        "cbr", "rar", "cb7", "7z", "cbt", "tar", "mobi", "azw", "azw3", "kfx", "fb2", "djvu", "txt", "doc", "docx", "rtf",
    ]

    /// `true` for PDFs that say so. Others are only recognized by their content (`PDFDocumentReader.isPDF(at:)`).
    var isPDF: Bool {
        normalizedFileExtension == "pdf"
    }

    /// Lowercased extension without its leading dot; `nil` when neither the book nor its local file has one.
    ///
    /// `fileExtension` describes the original and comes first: downloads are always stored as `<id>.epub`.
    public var normalizedFileExtension: String? {
        [fileExtension, localFileName.map { ($0 as NSString).pathExtension } ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "." }.lowercased() }
            .first { !$0.isEmpty }
    }

    /// `false` only for formats known to be unreadable. Server paths may have no extension, or something that merely
    /// looks like one (`Vol.1`), so anything unknown is left for the download validation to decide.
    public var isSupportedFormat: Bool {
        normalizedFileExtension.map { !Self.unsupportedExtensions.contains($0) } ?? true
    }
}

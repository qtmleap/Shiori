import Foundation

/// Shared file-size formatters; creating a `ByteCountFormatter` per row or per progress tick is expensive.
@MainActor
enum ByteSizeText {
    /// A single file: an empty one is spelled out, as `ByteCountFormatter.string(fromByteCount:countStyle:)` does.
    static func file(_ bytes: Int64) -> String {
        spelledZero.string(fromByteCount: bytes)
    }

    /// Totals and savings, which read "0 KB" rather than spelling zero out.
    static func total(_ bytes: Int64) -> String {
        numericZero.string(fromByteCount: bytes)
    }

    private static let spelledZero = makeFormatter(allowsNonnumericFormatting: true)
    private static let numericZero = makeFormatter(allowsNonnumericFormatting: false)

    private static func makeFormatter(allowsNonnumericFormatting: Bool) -> ByteCountFormatter {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = allowsNonnumericFormatting
        return formatter
    }
}

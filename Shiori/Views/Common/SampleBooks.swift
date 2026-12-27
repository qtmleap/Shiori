import Foundation
import ShioriCore

/// Wording of the "try sample books" action.
enum SampleBooksFeedback {
    static func result(isAvailable: Bool) -> (message: String, isError: Bool) {
        isAvailable
            ? (String(localized: "サンプル本を追加しました"), false)
            : (String(localized: "サンプル本を追加できませんでした"), true)
    }
}

extension LibraryStore {
    /// Every bundled sample is in the library and has its file.
    var hasReadableSampleBooks: Bool {
        let samples = catalog.books.filter { $0.source == .sample }
        guard samples.count >= SampleEPUBGenerator.defaultSamples.count else { return false }
        return samples.allSatisfy { sample in
            downloadManager.localURL(for: sample).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    /// Adds the bundled sample books and tells how it ended. Returns whether they can be opened.
    @discardableResult
    func addSampleBooks(reportingTo toasts: AppToastCenter?) async -> Bool {
        let seeded = await seedSampleEPUBsAsync()
        let isAvailable = seeded == SampleEPUBGenerator.defaultSamples.count && hasReadableSampleBooks
        let result = SampleBooksFeedback.result(isAvailable: isAvailable)
        toasts?.show(result.message, isError: result.isError)
        return !result.isError
    }
}

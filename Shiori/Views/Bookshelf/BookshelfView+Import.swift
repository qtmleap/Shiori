import ShioriCore
import SwiftUI
import UniformTypeIdentifiers

/// Files the document picker offers for import.
enum LocalBookImportTypes {
    static let allowedContentTypes: [UTType] = {
        var types: [UTType] = []
        for type in [.epub, UTType(filenameExtension: "cbz") ?? .zip, .zip, .pdf] where !types.contains(type) {
            types.append(type)
        }
        return types
    }()
}

extension BookshelfView {
    var importButton: some View {
        Button {
            showingFileImporter = true
        } label: {
            Label("ファイルをインポート", systemImage: "doc.badge.plus")
        }
        .disabled(isImporting)
    }

    func handleImport(_ result: Result<[URL], any Error>) {
        switch result {
            case let .success(urls):
                importBooks(from: urls)
            case let .failure(error):
                toastCenter?.show(error.localizedDescription, isError: true)
        }
    }

    func addSampleBooks() {
        guard !isImporting else { return }
        isImporting = true
        Task {
            await libraryStore.addSampleBooks(reportingTo: toastCenter)
            isImporting = false
        }
    }

    private func importBooks(from urls: [URL]) {
        guard !urls.isEmpty, !isImporting else { return }
        isImporting = true
        Task {
            let summary = await libraryStore.importLocalBooks(from: urls)
            isImporting = false
            libraryStore.reportImport(summary, to: toastCenter)
        }
    }
}

import ShioriCore
import SwiftUI

/// The way into the app without a server: imports book files right from the first-launch screen.
struct LocalImportCallToAction: View {
    let toasts: AppToastCenter
    let onImported: @MainActor () -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showingFileImporter = false
    @State private var isImporting = false
    @State private var isKeyboardVisible = false

    var body: some View {
        // The keyboard would push the button over the form.
        VStack {
            if !isKeyboardVisible {
                button
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, sizeClass == .regular ? 40 : 12)
            }
        }
        .frame(maxWidth: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: LocalBookImportTypes.allowedContentTypes,
            allowsMultipleSelection: true,
            onCompletion: handleImport,
        )
    }

    private var button: some View {
        Button {
            showingFileImporter = true
        } label: {
            Label {
                Text("ファイルを取り込む")
            } icon: {
                if isImporting {
                    ProgressView()
                } else {
                    Image(systemName: "doc.badge.plus")
                }
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: 440, minHeight: 36)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(isImporting)
        .accessibilityIdentifier("onboarding.importFiles")
    }

    private func handleImport(_ result: Result<[URL], any Error>) {
        switch result {
            case let .success(urls):
                guard !urls.isEmpty, !isImporting else { return }
                isImporting = true
                Task {
                    let summary = await libraryStore.importLocalBooks(from: urls)
                    isImporting = false
                    libraryStore.reportImport(summary, to: toasts)
                    if !summary.imported.isEmpty { onImported() }
                }
            case let .failure(error):
                toasts.show(error.localizedDescription, isError: true)
        }
    }
}

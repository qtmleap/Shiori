import ShioriCore
import SwiftUI

/// The ways into the app without a server: imports book files or adds the sample books right from the first-launch
/// screen.
struct LocalImportCallToAction: View {
    let toasts: AppToastCenter
    let onImported: @MainActor () -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showingFileImporter = false
    @State private var isImporting = false
    @State private var isAddingSamples = false
    @State private var isKeyboardVisible = false

    var body: some View {
        // The keyboard would push the buttons over the form.
        VStack {
            if !isKeyboardVisible {
                buttons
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

    private var buttons: some View {
        VStack(spacing: 4) {
            Button {
                showingFileImporter = true
            } label: {
                label("ファイルを取り込む", systemImage: "doc.badge.plus", isBusy: isImporting)
                    .frame(maxWidth: 440, minHeight: 36)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .accessibilityIdentifier("onboarding.importFiles")

            Button(action: addSampleBooks) {
                label("サンプル本を試す", systemImage: "sparkles", isBusy: isAddingSamples)
                    .frame(maxWidth: 440, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("onboarding.trySamples")
        }
        .disabled(isImporting || isAddingSamples)
    }

    private func label(_ title: LocalizedStringKey, systemImage: String, isBusy: Bool) -> some View {
        Label {
            Text(title)
        } icon: {
            if isBusy {
                ProgressView()
            } else {
                Image(systemName: systemImage)
            }
        }
        .font(.body.weight(.semibold))
    }

    private func addSampleBooks() {
        guard !isImporting, !isAddingSamples else { return }
        isAddingSamples = true
        Task {
            let isAvailable = await libraryStore.addSampleBooks(reportingTo: toasts)
            isAddingSamples = false
            if isAvailable {
                onImported()
            }
        }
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
                    if !summary.imported.isEmpty {
                        onImported()
                    }
                }
            case let .failure(error):
                toasts.show(error.localizedDescription, isError: true)
        }
    }
}

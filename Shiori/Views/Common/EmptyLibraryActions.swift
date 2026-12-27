import ShioriCore
import SwiftUI

/// What to do about an empty library: connect or sync, import files, or try the sample books.
///
/// The screen around it presents the sheets: this view goes away with the first book, and would take them along.
struct EmptyLibraryActions: View {
    let isBusy: Bool
    let onConnect: () -> Void
    let onImport: () -> Void
    let onAddSamples: () -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(JellyfinClient.self) private var jellyfinClient
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?

    var body: some View {
        VStack(spacing: 14) {
            serverButton
                .buttonStyle(.borderedProminent)

            Button(action: onImport) {
                Label("ファイルをインポート", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
            .accessibilityIdentifier("emptyLibrary.importFiles")

            Button(action: onAddSamples) {
                Label("サンプル本を試す", systemImage: "sparkles")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(isBusy)
            .accessibilityIdentifier("emptyLibrary.trySamples")

            // Keeps its space, so nothing moves when it appears.
            ProgressView()
                .opacity(isBusy ? 1 : 0)
                .accessibilityHidden(!isBusy)
        }
    }

    @ViewBuilder
    private var serverButton: some View {
        if jellyfinClient.isAuthenticationExpired {
            Button(action: onConnect) {
                Label("再ログイン", systemImage: "person.badge.key")
            }
        } else if !jellyfinClient.isConnected {
            Button(action: onConnect) {
                Label("Jellyfin に接続", systemImage: "server.rack")
            }
        } else {
            Button {
                Task { await libraryStore.syncJellyfinLibraryReportingFailure(to: toastCenter) }
            } label: {
                Label("Jellyfin と同期", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(libraryStore.catalog.isSyncingJellyfin)
        }
    }
}

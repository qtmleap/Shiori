import ShioriCore
import SwiftUI

/// Replaces the tabs while the library database cannot be read.
struct PersistenceRecoveryView: View {
    let toasts: AppToastCenter

    @Environment(LibraryStore.self) private var libraryStore
    @State private var isWorking = false
    @State private var confirmingReset = false

    var body: some View {
        ContentUnavailableView {
            Label("ライブラリを読み込めませんでした", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            if let message = libraryStore.persistenceLoadErrorMessage {
                Text(message)
            }
        } actions: {
            VStack(spacing: 12) {
                Button {
                    run(retry)
                } label: {
                    if isWorking {
                        ProgressView()
                    } else {
                        Text("再読み込み")
                    }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("persistenceRecovery.retry")

                if libraryStore.canOfferStoreReset {
                    Button("データベースを初期化", role: .destructive) { confirmingReset = true }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .accessibilityIdentifier("persistenceRecovery.reset")
                }
            }
            .disabled(isWorking)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("persistenceRecovery.view")
        .confirmationDialog(
            "データベースを初期化しますか？", isPresented: $confirmingReset, titleVisibility: .visible,
        ) {
            Button("バックアップして初期化", role: .destructive) { run(reset) }
                .accessibilityIdentifier("persistenceRecovery.reset.confirm")
            Button("キャンセル", role: .cancel) {}
                .accessibilityIdentifier("persistenceRecovery.reset.cancel")
        } message: {
            Text("本棚・しおり・読書履歴が空になります。現在のデータベースは端末内にバックアップされます。")
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            await work()
            isWorking = false
        }
    }

    private func retry() async {
        guard await !libraryStore.retryLoadPersistedState() else { return }
        toasts.show(
            libraryStore.persistenceLoadErrorMessage ?? String(localized: "ライブラリを読み込めませんでした"), isError: true,
        )
    }

    private func reset() async {
        do {
            try await libraryStore.resetCorruptedPersistentStore()
        } catch {
            toasts.show(error.localizedDescription, isError: true)
        }
    }
}

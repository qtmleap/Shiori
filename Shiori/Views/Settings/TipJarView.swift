import ShioriCore
import SwiftUI

/// Optional one-time tips. Nothing in the app depends on them.
struct TipJarView: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(AppToastCenter.self) private var toastCenter
    @State private var store: TipJarStore

    init(store: TipJarStore? = nil) {
        _store = State(initialValue: store ?? TipJarStore())
    }

    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    var body: some View {
        Form {
            switch store.catalog {
                case .loading:
                    Section {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 88)
                            .shioriCardRow(appearance)
                    }
                case .unavailable:
                    Section {
                        unavailableRow
                            .shioriCardRow(appearance)
                    }
                case let .available(products):
                    Section {
                        ForEach(products) { product in
                            tipRow(product)
                                .shioriCardRow(appearance)
                        }
                    } footer: {
                        Text("応援は任意です。すべての機能は無料のまま使えます。")
                            .foregroundStyle(palette.secondaryText)
                    }
            }

            Section {
                Button {
                    Task { await show(store.restore()) }
                } label: {
                    HStack {
                        Text("購入を復元")
                        Spacer()
                        if store.isRestoring { ProgressView() }
                    }
                }
                .disabled(store.isBusy)
                .shioriCardRow(appearance)
                .accessibilityIdentifier("tipJar.restore")
            }
        }
        .shioriReadableScrollWidth()
        .navigationTitle("Shiori を応援する")
        .navigationBarTitleDisplayMode(.inline)
        .shioriScreenStyle(appearance)
        .task { await store.load() }
    }

    private func tipRow(_ product: TipProduct) -> some View {
        Button {
            Task { await show(store.purchase(product.id)) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: product.id.icon)
                    .foregroundStyle(Color.accentColor)
                    .frame(minWidth: 28)
                Text(product.name)
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 8)
                if store.purchasing == product.id {
                    ProgressView()
                } else {
                    Text(product.price)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                }
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .disabled(store.isBusy)
        .accessibilityIdentifier(product.id.rawValue)
    }

    private var unavailableRow: some View {
        ContentUnavailableView {
            Label("現在ご利用いただけません", systemImage: "heart")
        } description: {
            Text("App Store の商品情報を取得できませんでした。時間をおいてお試しください。")
        } actions: {
            Button("再試行") {
                Task { await store.load() }
            }
            .buttonStyle(.bordered)
        }
    }

    private func show(_ message: TipJarStore.Message?) {
        guard let message else { return }
        toastCenter.show(message.text, isError: message.isError)
    }
}

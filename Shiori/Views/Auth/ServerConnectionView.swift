import ShioriCore
import SwiftUI

/// Jellyfin connection view supporting both Settings sheet presentation and full-screen first-launch onboarding.
struct ServerConnectionView: View {
    enum PresentationMode {
        case sheet
        case onboarding
    }

    var mode: PresentationMode = .sheet
    var onComplete: (() -> Void)?
    var onSkip: (() -> Void)?

    @Environment(JellyfinClient.self) var jellyfinClient
    @Environment(LibraryStore.self) var libraryStore
    @Environment(SettingsStore.self) var settingsStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.horizontalSizeClass) var sizeClass

    var isRegularWidth: Bool {
        sizeClass == .regular
    }

    var isOnboarding: Bool {
        mode == .onboarding
    }

    enum AuthMethod: String, CaseIterable, Identifiable {
        case quickConnect = "Quick Connect"
        case password = "パスワード"

        var id: String { rawValue }
        var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    }

    @State var authMethod: AuthMethod = .quickConnect
    @State var serverURLInput: String = ""
    @State var quickConnectCode: String?
    @State var isLoading = false
    @State var isPolling = false
    @State var errorMessage: String?
    @State var copiedToast = false

    @State var username = ""
    @State var password = ""
    @State var pollingTask: Task<Void, Never>?

    var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    var hasServerURL: Bool {
        !serverURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSubmit: Bool {
        guard !isLoading && hasServerURL else { return false }
        switch authMethod {
            case .quickConnect:
                return true
            case .password:
                return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        let palette = ShioriPalette(appearance: appearance)
        NavigationStack {
            Group {
                if isRegularWidth {
                    regularWidthBody(palette: palette)
                } else {
                    compactBody(palette: palette)
                }
            }
            .navigationTitle(isOnboarding ? "" : "サーバーに接続")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isOnboarding {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("あとで") {
                            stopPolling()
                            onSkip?()
                            dismiss()
                        }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("キャンセル") {
                            stopPolling()
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                if serverURLInput.isEmpty, let existing = jellyfinClient.session?.serverURL {
                    serverURLInput = existing
                }
            }
            .onChange(of: authMethod) { _, newValue in
                errorMessage = nil
                if newValue == .password {
                    stopPolling()
                }
            }
            .onDisappear {
                stopPolling()
            }
            .background {
                palette.backgroundGradient.ignoresSafeArea()
            }
        }
        .preferredColorScheme(palette.preferredColorScheme)
        .tint(.accentColor)
        .presentationBackground(
            palette.isCustomWarmTheme
                ? AnyShapeStyle(palette.backgroundTop)
                : AnyShapeStyle(.regularMaterial),
        )
    }
}

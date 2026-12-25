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
    /// Outlives this screen, so a failed first sync is still told after it closed.
    @Environment(AppToastCenter.self) var appToasts: AppToastCenter?

    var isRegularWidth: Bool {
        sizeClass == .regular
    }

    var isOnboarding: Bool {
        mode == .onboarding
    }

    typealias AuthMethod = ServerConnectionModel.AuthMethod

    @State var model = ServerConnectionModel()
    /// Errors of this screen; the app's toasts are hidden behind it.
    @State private var screenToasts = AppToastCenter()

    var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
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
                            model.dismiss()
                            onSkip?()
                            dismiss()
                        }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("キャンセル") {
                            model.dismiss()
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                if model.serverURLInput.isEmpty, let existing = jellyfinClient.session?.serverURL {
                    model.serverURLInput = existing
                }
            }
            .onChange(of: model.authMethod) { _, _ in
                model.authMethodDidChange()
            }
            .background {
                palette.backgroundGradient.ignoresSafeArea()
            }
        }
        // On the stack, not its content: a size class change swaps the content while the screen stays up.
        .onDisappear {
            model.dismiss()
        }
        .onChange(of: model.errorRevision) { _, _ in
            if let message = model.errorMessage { screenToasts.show(message, isError: true) }
        }
        // Clears the primary action bar.
        .appToastOverlay(screenToasts, bottomPadding: 88)
        .preferredColorScheme(palette.preferredColorScheme)
        .tint(.accentColor)
        .presentationBackground(
            palette.isCustomWarmTheme
                ? AnyShapeStyle(palette.backgroundTop)
                : AnyShapeStyle(.regularMaterial),
        )
    }
}

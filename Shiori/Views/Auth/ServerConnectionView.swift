import JellyfinSDK
import JellyfinSDKUI
import ShioriCore
import SwiftUI

/// Jellyfin sign-in, as the first-launch onboarding or as a sheet. The screens are the SDK's `JellyfinLoginView`; this
/// wrapper gives them Shiori's look and decides what an accepted login does (`ServerSignIn`).
struct ServerConnectionView: View {
    enum PresentationMode {
        case sheet
        case onboarding
    }

    var mode: PresentationMode = .sheet
    /// The presenter closes its presentation here. Without it the screen calls `dismiss`, which may only close the
    /// Quick Connect sheet on top.
    var onComplete: (@MainActor () -> Void)?
    var onSkip: (@MainActor () -> Void)?
    /// Onboarding only: books were imported, or the samples added, instead of signing in.
    var onImported: (@MainActor () -> Void)?

    @Environment(ShioriCore.JellyfinClient.self) private var jellyfinClient
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss
    /// Outlives this screen, so a failed first sync is still told after it closed.
    @Environment(AppToastCenter.self) private var appToasts: AppToastCenter?
    /// Messages about this sheet; the app's toasts are hidden behind it.
    @State private var sheetToasts = AppToastCenter()

    /// Onboarding covers the whole app, so it also shows what the app itself has to say.
    private var visibleToasts: AppToastCenter {
        mode == .onboarding ? appToasts ?? sheetToasts : sheetToasts
    }

    var body: some View {
        JellyfinLoginView(configuration: configuration, provider: loginProvider) {
            Image("ShioriLogo")
                .resizable()
                .scaledToFit()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if mode == .onboarding {
                LocalImportCallToAction(toasts: visibleToasts, onImported: { onImported?() })
            }
        }
        .shioriSheetStyle(settingsStore.shelfAppearance)
        .tint(Color.accentColor)
        .appToastOverlay(visibleToasts, bottomPadding: mode == .onboarding ? 136 : 16)
    }

    private var loginProvider: any JellyfinAuthProvider {
        let toasts = visibleToasts
        return ConnectionSecurityReportingProvider(base: jellyfinClient.loginProvider) {
            toasts.show(ConnectionSecurityFeedback.message, isError: true)
        }
    }

    private var configuration: JellyfinLoginConfiguration {
        let signIn = signIn
        return JellyfinLoginConfiguration(
            appName: "Shiori",
            accentColor: .accentColor,
            onAccentColor: .white,
            dismissButton: dismissButton,
            mode: ServerSignIn.loginMode(
                session: jellyfinClient.session,
                isExpired: jellyfinClient.isAuthenticationExpired,
            ),
            onAuthenticated: { try await signIn.complete($0) },
        )
    }

    private var signIn: ServerSignIn {
        let (library, toasts, onComplete, dismiss) = (libraryStore, appToasts, onComplete, dismiss)
        return ServerSignIn(
            client: jellyfinClient,
            syncLibrary: { await library.syncJellyfinLibraryAwaitingResult() },
            reportSyncFailure: { toasts?.show($0, isError: true) },
            finish: {
                if let onComplete { onComplete() } else { dismiss() }
            },
        )
    }

    private var dismissButton: JellyfinLoginConfiguration.DismissAction {
        let (onSkip, dismiss) = (onSkip, dismiss)
        guard mode == .onboarding else { return .cancel { dismiss() } }
        return .later {
            onSkip?()
            dismiss()
        }
    }
}

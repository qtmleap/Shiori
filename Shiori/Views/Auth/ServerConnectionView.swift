import JellyfinSDK
import JellyfinSDKUI
import ShioriCore
import SwiftUI
import UIKit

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

    @Environment(ShioriCore.JellyfinClient.self) private var jellyfinClient
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss
    /// Outlives this screen, so a failed first sync is still told after it closed.
    @Environment(AppToastCenter.self) private var appToasts: AppToastCenter?

    var body: some View {
        let palette = ShioriPalette(appearance: settingsStore.shelfAppearance)
        JellyfinLoginView(configuration: configuration, provider: jellyfinClient.loginProvider) {
            Image("ShioriLogo")
                .resizable()
                .scaledToFit()
        }
        .preferredColorScheme(palette.preferredColorScheme)
    }

    private var configuration: JellyfinLoginConfiguration {
        let signIn = signIn
        return JellyfinLoginConfiguration(
            appName: "Shiori",
            // A calm indigo: the app's red is reserved for destruction.
            accentColor: Self.dynamicColor(light: 0x2B4C7E, dark: 0x5E94E4),
            onAccentColor: Self.dynamicColor(light: 0xFFFFFF, dark: 0x0A1422),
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

    private static func dynamicColor(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1,
            )
        })
    }
}

import ShioriCore
import SwiftUI
import UIKit

/// Full-screen biometric lock overlay backed by Face ID / Touch ID (with iOS device passcode fallback).
struct AppLockOverlayView: View {
    /// Erases the whole library; `nil` hides the offer.
    var onEmergencyReset: (@MainActor () async throws -> Void)?

    @Environment(AppLockManager.self) private var lockManager
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.openURL) private var openURL
    @State private var confirmingReset = false
    @State private var isResetting = false
    /// The app's toasts are covered by this window.
    @State private var toastCenter = AppToastCenter()

    private var palette: ShioriPalette {
        ShioriPalette(appearance: settingsStore.shelfAppearance)
    }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 14) {
                Image("ShioriLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 68, height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 4)

                Text("Shiori はロックされています")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(palette.primaryText)

                if let error = lockManager.authUnavailableReason ?? lockManager.lastAuthError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }

            unlockButton

            if lockManager.isAuthUnavailable {
                unavailableActions
            }

            Spacer()
        }
        .disabled(isResetting)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            palette.backgroundGradient.ignoresSafeArea()
        }
        .appToastOverlay(toastCenter)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("applock.overlay")
        .task {
            await lockManager.unlock()
        }
    }

    private var unlockButton: some View {
        Button {
            Task { await lockManager.unlock() }
        } label: {
            HStack(spacing: 8) {
                if lockManager.isAuthenticating || isResetting {
                    ProgressView()
                        .tint(.white)
                } else if lockManager.isAuthUnavailable {
                    Image(systemName: "arrow.clockwise")
                    Text("再試行")
                } else {
                    Image(systemName: lockManager.biometricIconName)
                    Text("\(lockManager.biometricTypeName) でロック解除")
                }
            }
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 28)
            .frame(minHeight: 50)
            .background(Color.accentColor, in: Capsule())
        }
        .disabled(lockManager.isAuthenticating)
        .accessibilityIdentifier("applock.unlock")
    }

    /// The device passcode is off, so nothing can unlock the app until it is set again.
    private var unavailableActions: some View {
        VStack(spacing: 12) {
            Button("iOS 設定を開く") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
            .buttonStyle(.bordered)

            if let onEmergencyReset {
                Button("すべてのデータを消去してロックをリセット", role: .destructive) {
                    confirmingReset = true
                }
                .font(.subheadline)
                .foregroundStyle(.red)
                .accessibilityIdentifier("applock.reset")
                .confirmationDialog(
                    "すべてのデータを消去しますか？", isPresented: $confirmingReset, titleVisibility: .visible,
                ) {
                    Button("すべてのデータを消去", role: .destructive) { eraseEverything(using: onEmergencyReset) }
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("すべてのアカウントの蔵書、読み込んだ書籍、しおり、読書履歴、ダウンロードが完全に削除されます。この操作は取り消せません。")
                }
            }
        }
    }

    private func eraseEverything(using erase: @escaping @MainActor () async throws -> Void) {
        guard !isResetting else { return }
        isResetting = true
        Task {
            defer { isResetting = false }
            do {
                try await erase()
                lockManager.disableLockAfterDataWipe()
            } catch {
                // Something may be left to protect: the app stays locked.
                toastCenter.show(error.localizedDescription, isError: true)
            }
        }
    }
}

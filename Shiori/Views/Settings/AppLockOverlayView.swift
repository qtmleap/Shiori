import ShioriCore
import SwiftUI

/// Full-screen biometric lock overlay backed by Face ID / Touch ID (with iOS device passcode fallback).
struct AppLockOverlayView: View {
    @EnvironmentObject private var lockManager: AppLockManager
    @EnvironmentObject private var libraryStore: LibraryStore

    private var palette: ShioriPalette {
        ShioriPalette(appearance: libraryStore.settings.shelfAppearance)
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

                if let error = lockManager.lastAuthError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }

            Button {
                Task { await lockManager.unlock() }
            } label: {
                HStack(spacing: 8) {
                    if lockManager.isAuthenticating {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: lockManager.biometricIconName)
                        Text("\(lockManager.biometricTypeName) でロック解除")
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 28)
                .frame(height: 50)
                .background(Color.accentColor, in: Capsule())
            }
            .disabled(lockManager.isAuthenticating)

            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            palette.backgroundGradient.ignoresSafeArea()
        }
        .task {
            await lockManager.unlock()
        }
    }
}

import ShioriCore
import SwiftUI

extension ServerConnectionView {
    @ViewBuilder
    func quickConnectCodeSectionContent(code: String) -> some View {
        VStack(spacing: 10) {
            Text("Jellyfin でコードを承認")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            Text(formatCode(code))
                .font(.system(size: 40, weight: .bold, design: .monospaced))
                .tracking(4)
                .foregroundStyle(Color.accentColor)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            if model.isPolling {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("承認待ち…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if model.errorMessage != nil {
                Text("期限切れ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .shioriCardRow(appearance)

        Button {
            UIPasteboard.general.string = code
            model.copiedToast = true
        } label: {
            Label(
                model.copiedToast ? String(localized: "コピー済") : String(localized: "コピー"),
                systemImage: model.copiedToast ? "checkmark" : "doc.on.doc",
            )
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .shioriCardRow(appearance)

        Button {
            Task { await connectWithQuickConnect() }
        } label: {
            Label("再発行", systemImage: "arrow.clockwise")
        }
        .shioriCardRow(appearance)
    }

    var primaryActionBar: some View {
        let palette = ShioriPalette(appearance: appearance)
        return VStack(spacing: 8) {
            Button {
                Task {
                    switch model.authMethod {
                        case .quickConnect:
                            await connectWithQuickConnect()
                        case .password:
                            await loginWithPassword()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if model.isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: model.authMethod == .quickConnect ? "bolt.shield.fill" : "person.badge.key.fill")
                        Text(model.authMethod == .quickConnect ? String(localized: "Quick Connect で接続") :
                            String(localized: "ログイン"))
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    model.canSubmit ? Color.accentColor : Color.secondary.opacity(0.35),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                )
            }
            .disabled(!model.canSubmit)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(palette.backgroundBottom)
    }

    func formatCode(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        if trimmed.count == 6 {
            let idx = trimmed.index(trimmed.startIndex, offsetBy: 3)
            return "\(trimmed[..<idx]) \(trimmed[idx...])"
        }
        return trimmed
    }

    var services: ServerConnectionModel.Services {
        let toasts = appToasts
        return ServerConnectionModel.Services(
            client: jellyfinClient,
            syncLibrary: { await libraryStore.syncJellyfinLibraryAwaitingResult() },
            reportSyncFailure: { toasts?.show($0, isError: true) },
            finish: {
                onComplete?()
                dismiss()
            },
        )
    }

    func connectWithQuickConnect() async {
        await model.connectWithQuickConnect(using: services)
    }

    func loginWithPassword() async {
        await model.loginWithPassword(using: services)
    }
}

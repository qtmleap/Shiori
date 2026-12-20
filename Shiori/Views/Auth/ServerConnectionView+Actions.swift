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

            if isPolling {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("承認待ち…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .shioriCardRow(appearance)

        Button {
            UIPasteboard.general.string = code
            copiedToast = true
        } label: {
            Label(
                copiedToast ? String(localized: "コピー済") : String(localized: "コピー"),
                systemImage: copiedToast ? "checkmark" : "doc.on.doc",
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
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Button {
                Task {
                    switch authMethod {
                        case .quickConnect:
                            await connectWithQuickConnect()
                        case .password:
                            await loginWithPassword()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: authMethod == .quickConnect ? "bolt.shield.fill" : "person.badge.key.fill")
                        Text(authMethod == .quickConnect ? String(localized: "Quick Connect で接続") : String(localized: "ログイン"))
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    canSubmit ? Color.accentColor : Color.secondary.opacity(0.35),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                )
            }
            .disabled(!canSubmit)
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

    func connectWithQuickConnect() async {
        stopPolling()
        errorMessage = nil
        copiedToast = false
        isLoading = true
        defer { isLoading = false }

        do {
            let (normalized, info) = try await jellyfinClient.fetchPublicInfo(serverURL: serverURLInput)
            serverURLInput = normalized
            let result = try await jellyfinClient.initiateQuickConnect(serverURL: normalized)
            quickConnectCode = result.code
            beginPolling(url: normalized, info: info, secret: result.secret)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func beginPolling(url: String, info: JellyfinPublicInfo, secret: String) {
        isPolling = true
        pollingTask = Task {
            for _ in 0 ..< 120 {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }

                do {
                    let status = try await jellyfinClient.checkQuickConnect(serverURL: url, secret: secret)
                    if status.authenticated == true {
                        _ = try await jellyfinClient.authenticateWithQuickConnect(
                            serverURL: url,
                            serverInfo: info,
                            secret: secret,
                        )
                        isPolling = false
                        await libraryStore.syncBooksFromJellyfin()
                        onComplete?()
                        dismiss()
                        return
                    }
                } catch {
                    // Retry transient poll failures
                }
            }
            isPolling = false
            errorMessage = String(localized: "タイムアウトしました。再発行してください。")
        }
    }

    func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
        isPolling = false
    }

    func loginWithPassword() async {
        stopPolling()
        errorMessage = nil
        isLoading = true
        defer { isLoading = false }

        do {
            let (normalized, info) = try await jellyfinClient.fetchPublicInfo(serverURL: serverURLInput)
            serverURLInput = normalized
            _ = try await jellyfinClient.authenticateByName(
                serverURL: normalized,
                serverInfo: info,
                username: username.trimmingCharacters(in: .whitespaces),
                password: password,
            )
            await libraryStore.syncBooksFromJellyfin()
            onComplete?()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

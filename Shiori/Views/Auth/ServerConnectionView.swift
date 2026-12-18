import ShioriCore
import SwiftUI

/// Jellyfin connection sheet with segmented Quick Connect / Password tabs and bottom primary CTA outside Form.
struct ServerConnectionView: View {
    @EnvironmentObject private var jellyfinClient: JellyfinClient
    @EnvironmentObject private var libraryStore: LibraryStore
    @Environment(\.dismiss) private var dismiss

    enum AuthMethod: String, CaseIterable, Identifiable {
        case quickConnect = "Quick Connect"
        case password = "パスワード"

        var id: String { rawValue }
        var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    }

    @State private var authMethod: AuthMethod = .quickConnect
    @State private var serverURLInput: String = ""
    @State private var quickConnectCode: String?
    @State private var isLoading = false
    @State private var isPolling = false
    @State private var errorMessage: String?
    @State private var copiedToast = false

    @State private var username = ""
    @State private var password = ""
    @State private var pollingTask: Task<Void, Never>?

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    private var hasServerURL: Bool {
        !serverURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSubmit: Bool {
        guard !isLoading && hasServerURL else { return false }
        switch authMethod {
        case .quickConnect:
            return true
        case .password:
            return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 14) {
                    JellyfinLogoView(size: 40, showWordmark: true)

                    Picker("認証方式", selection: $authMethod) {
                        ForEach(AuthMethod.allCases) { method in
                            Text(method.title).tag(method)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)

                Form {
                    Section("サーバー URL") {
                        TextField(
                            "",
                            text: $serverURLInput,
                            prompt: Text(verbatim: "http://192.168.1.10:8096").foregroundStyle(.secondary)
                        )
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(.primary)
                        .onSubmit {
                            if authMethod == .quickConnect {
                                Task { await connectWithQuickConnect() }
                            }
                        }
                        .shioriCardRow(appearance)
                    }

                    if authMethod == .quickConnect {
                        if let code = quickConnectCode {
                            Section("Quick Connect") {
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
                                        systemImage: copiedToast ? "checkmark" : "doc.on.doc"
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
                        }
                    } else {
                        Section("アカウント") {
                            TextField("ユーザー名", text: $username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .shioriCardRow(appearance)

                            SecureField("パスワード", text: $password)
                                .onSubmit {
                                    if canSubmit {
                                        Task { await loginWithPassword() }
                                    }
                                }
                                .shioriCardRow(appearance)
                        }
                    }

                    if let errorMessage, authMethod == .quickConnect && quickConnectCode != nil {
                        Section {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .font(.caption)
                                .shioriCardRow(appearance)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if authMethod == .password || quickConnectCode == nil {
                        primaryActionBar
                    }
                }
            }
            .navigationTitle("サーバーに接続")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        stopPolling()
                        dismiss()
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
        }
        .shioriSheetStyle(appearance)
    }

    private var primaryActionBar: some View {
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
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .disabled(!canSubmit)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(palette.backgroundBottom)
    }

    private func formatCode(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        if trimmed.count == 6 {
            let idx = trimmed.index(trimmed.startIndex, offsetBy: 3)
            return "\(trimmed[..<idx]) \(trimmed[idx...])"
        }
        return trimmed
    }

    private func connectWithQuickConnect() async {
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

    private func beginPolling(url: String, info: JellyfinPublicInfo, secret: String) {
        isPolling = true
        pollingTask = Task {
            for _ in 0..<120 {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }

                do {
                    let status = try await jellyfinClient.checkQuickConnect(serverURL: url, secret: secret)
                    if status.authenticated == true {
                        _ = try await jellyfinClient.authenticateWithQuickConnect(
                            serverURL: url,
                            serverInfo: info,
                            secret: secret
                        )
                        isPolling = false
                        await libraryStore.syncBooksFromJellyfin()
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

    private func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
        isPolling = false
    }

    private func loginWithPassword() async {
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
                password: password
            )
            await libraryStore.syncBooksFromJellyfin()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

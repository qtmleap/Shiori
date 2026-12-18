import ShioriCore
import SwiftUI

/// Quick Connect-first Jellyfin connection sheet.
struct ServerConnectionView: View {
    @EnvironmentObject private var jellyfinClient: JellyfinClient
    @EnvironmentObject private var libraryStore: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var serverURLInput: String = ""
    @State private var serverName: String?
    @State private var quickConnectCode: String?
    @State private var isLoading = false
    @State private var isPolling = false
    @State private var pollingTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var copiedToast = false

    @State private var showPasswordFallback = false
    @State private var probedURL: String?
    @State private var probedInfo: JellyfinPublicInfo?
    @State private var username = ""
    @State private var password = ""

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        JellyfinLogoView(size: 46, showWordmark: true)
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(Color.clear)
                }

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
                            Task { await connectWithQuickConnect() }
                        }
                        .shioriCardRow(appearance)

                    Button {
                        Task { await connectWithQuickConnect() }
                    } label: {
                        HStack {
                            Spacer()
                            if isLoading {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                HStack(spacing: 6) {
                                    Image(systemName: "bolt.shield.fill")
                                    Text("Quick Connect で接続")
                                }
                                .font(.headline)
                                .foregroundStyle(.white)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoading || serverURLInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .shioriCardRow(appearance)
                }

                if let code = quickConnectCode {
                    Section(serverName ?? "Quick Connect") {
                        VStack(spacing: 12) {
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

                            HStack(spacing: 12) {
                                Button {
                                    UIPasteboard.general.string = code
                                    copiedToast = true
                                } label: {
                                    Label(copiedToast ? String(localized: "コピー済") : String(localized: "コピー"), systemImage: "doc.on.doc")
                                }
                                .buttonStyle(.bordered)

                                Button("再発行") {
                                    Task { await connectWithQuickConnect() }
                                }
                                .buttonStyle(.bordered)
                            }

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
                        .shioriCardRow(appearance)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.caption)
                            .shioriCardRow(appearance)
                    }
                }

                if showPasswordFallback {
                    Section("パスワードログイン") {
                        TextField("ユーザー名", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .shioriCardRow(appearance)
                        SecureField("パスワード", text: $password)
                            .shioriCardRow(appearance)
                        Button("ログイン") {
                            Task { await loginWithPassword() }
                        }
                        .fontWeight(.semibold)
                        .disabled(isLoading || username.trimmingCharacters(in: .whitespaces).isEmpty)
                        .shioriCardRow(appearance)
                    }
                } else {
                    Section {
                        Button {
                            showPasswordFallback = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "key")
                                    .foregroundStyle(.secondary)
                                Text("パスワードでログイン")
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                        .shioriCardRow(appearance)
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
            .onDisappear {
                stopPolling()
            }
        }
        .shioriSheetStyle(appearance)
    }

    private func formatCode(_ code: String) -> String {
        if code.count == 6 {
            let mid = code.index(code.startIndex, offsetBy: 3)
            return "\(code[..<mid]) \(code[mid...])"
        }
        return code
    }

    private func connectWithQuickConnect() async {
        stopPolling()
        errorMessage = nil
        copiedToast = false
        isLoading = true
        do {
            let (normalized, info) = try await jellyfinClient.fetchPublicInfo(serverURL: serverURLInput)
            self.probedURL = normalized
            self.probedInfo = info
            self.serverName = info.serverName

            let result = try await jellyfinClient.initiateQuickConnect(serverURL: normalized)
            self.quickConnectCode = result.code
            self.isLoading = false
            beginPolling(url: normalized, info: info, secret: result.secret)
        } catch {
            self.isLoading = false
            self.quickConnectCode = nil
            self.errorMessage = error.localizedDescription
        }
    }

    private func beginPolling(url: String, info: JellyfinPublicInfo, secret: String) {
        isPolling = true
        pollingTask = Task {
            for _ in 0..<120 {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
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
            let url: String
            let info: JellyfinPublicInfo
            if let probedURL, let probedInfo {
                url = probedURL
                info = probedInfo
            } else {
                let fetched = try await jellyfinClient.fetchPublicInfo(serverURL: serverURLInput)
                url = fetched.normalizedURL
                info = fetched.info
            }
            _ = try await jellyfinClient.authenticateByName(
                serverURL: url,
                serverInfo: info,
                username: username,
                password: password
            )
            await libraryStore.syncBooksFromJellyfin()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

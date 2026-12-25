import ShioriCore
import SwiftUI

extension ServerConnectionView {
    func compactBody(palette: ShioriPalette) -> some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            VStack(spacing: isOnboarding ? 12 : 14) {
                if isOnboarding {
                    VStack(spacing: 10) {
                        HStack(spacing: 12) {
                            Image("ShioriLogo")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 40, height: 40)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)

                            Image(systemName: "link")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            JellyfinLogoView(size: 32, showWordmark: true)
                        }

                        VStack(spacing: 4) {
                            Text("Jellyfin サーバーに接続")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(palette.primaryText)

                            Text("蔵書や漫画を同期して、すぐに読み始められます。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.bottom, 4)
                } else {
                    JellyfinLogoView(size: 40, showWordmark: true)
                }

                Picker("認証方式", selection: $model.authMethod) {
                    ForEach(AuthMethod.allCases) { method in
                        Text(method.title).tag(method)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 16)
            .padding(.top, isOnboarding ? 6 : 12)
            .padding(.bottom, 8)

            Form {
                Section("サーバー URL") {
                    TextField(
                        "",
                        text: $model.serverURLInput,
                        prompt: Text(verbatim: "https://jellyfin.example.com").foregroundStyle(.secondary),
                    )
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.primary)
                    .onSubmit {
                        if model.authMethod == .quickConnect {
                            Task { await connectWithQuickConnect() }
                        }
                    }
                    .shioriCardRow(appearance)
                }

                if model.authMethod == .quickConnect {
                    if let code = model.quickConnectCode {
                        Section("Quick Connect") {
                            quickConnectCodeSectionContent(code: code)
                        }
                    }
                } else {
                    Section("アカウント") {
                        TextField("ユーザー名", text: $model.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .shioriCardRow(appearance)

                        SecureField("パスワード", text: $model.password)
                            .onSubmit {
                                if model.canSubmit {
                                    Task { await loginWithPassword() }
                                }
                            }
                            .shioriCardRow(appearance)
                    }
                }

                if let errorMessage = model.errorMessage, model.authMethod == .quickConnect && model.quickConnectCode != nil {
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
                if model.authMethod == .password || model.quickConnectCode == nil {
                    primaryActionBar
                }
            }
        }
    }

    // swiftlint:disable cyclomatic_complexity function_body_length
    /// iPad (regular width) centered readable card layout that adapts cleanly to both Portrait & Landscape.
    func regularWidthBody(palette: ShioriPalette) -> some View {
        @Bindable var model = model
        return GeometryReader { geo in
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 14) {
                        if isOnboarding {
                            HStack(spacing: 16) {
                                Image("ShioriLogo")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .shadow(color: .black.opacity(0.14), radius: 6, y: 3)

                                Image(systemName: "link")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                JellyfinLogoView(size: 42, showWordmark: true)
                            }

                            VStack(spacing: 6) {
                                Text("Jellyfin サーバーに接続")
                                    .font(.title2.weight(.bold))
                                    .foregroundStyle(palette.primaryText)

                                Text("蔵書や漫画を同期して、すぐに読み始められます。")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                        } else {
                            JellyfinLogoView(size: 44, showWordmark: true)
                        }
                    }
                    .padding(.top, 8)

                    VStack(spacing: 18) {
                        Picker("認証方式", selection: $model.authMethod) {
                            ForEach(AuthMethod.allCases) { method in
                                Text(method.title).tag(method)
                            }
                        }
                        .pickerStyle(.segmented)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("サーバー URL")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                                .padding(.leading, 4)

                            TextField(
                                "",
                                text: $model.serverURLInput,
                                prompt: Text(verbatim: "https://jellyfin.example.com").foregroundStyle(.secondary),
                            )
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(
                                palette.backgroundTop.opacity(0.7),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 1),
                            )
                            .onSubmit {
                                if model.authMethod == .quickConnect {
                                    Task { await connectWithQuickConnect() }
                                }
                            }
                        }

                        if model.authMethod == .quickConnect, let code = model.quickConnectCode {
                            VStack(spacing: 12) {
                                Text("Jellyfin でコードを承認")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)

                                Text(formatCode(code))
                                    .font(.system(size: 42, weight: .bold, design: .monospaced))
                                    .tracking(4)
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.vertical, 12)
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
                                }

                                HStack(spacing: 12) {
                                    Button {
                                        UIPasteboard.general.string = code
                                        model.copiedToast = true
                                    } label: {
                                        Label(
                                            model.copiedToast ? String(localized: "コピー済") : String(localized: "コピー"),
                                            systemImage: model.copiedToast ? "checkmark" : "doc.on.doc",
                                        )
                                        .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.bordered)

                                    Button {
                                        Task { await connectWithQuickConnect() }
                                    } label: {
                                        Label("再発行", systemImage: "arrow.clockwise")
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        } else if model.authMethod == .password {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("アカウント")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .textCase(.uppercase)
                                    .padding(.leading, 4)

                                VStack(spacing: 0) {
                                    TextField("ユーザー名", text: $model.username)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 12)

                                    Divider().padding(.leading, 14)

                                    SecureField("パスワード", text: $model.password)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 12)
                                        .onSubmit {
                                            if model.canSubmit {
                                                Task { await loginWithPassword() }
                                            }
                                        }
                                }
                                .background(
                                    palette.backgroundTop.opacity(0.7),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color.primary.opacity(0.08), lineWidth: 1),
                                )
                            }
                        }

                        if let errorMessage = model.errorMessage {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        if model.authMethod == .password || model.quickConnectCode == nil {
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
                                        Image(systemName: model.authMethod == .quickConnect ? "bolt.shield.fill" :
                                            "person.badge.key.fill")
                                        Text(model.authMethod == .quickConnect ? String(localized: "Quick Connect で接続") :
                                            String(localized: "ログイン"))
                                    }
                                }
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                                .background(
                                    model.canSubmit ? Color.accentColor : Color.accentColor.opacity(0.42),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                                )
                            }
                            .disabled(!model.canSubmit)
                            .padding(.top, 4)
                        }
                    }
                    .padding(24)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: .black.opacity(0.06), radius: 14, y: 6)
                }
                .frame(maxWidth: ShioriLayout.onboardingMaxWidth)
                .padding(.horizontal, 24)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, minHeight: geo.size.height * 0.88)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    // swiftlint:enable cyclomatic_complexity function_body_length
}

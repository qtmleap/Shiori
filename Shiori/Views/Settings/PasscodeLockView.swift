import ShioriCore
import SwiftUI

/// Full-screen 4-digit passcode + Face ID / Touch ID lock overlay (iBunkoHD/S privacy lock).
struct PasscodeLockView: View {
    enum Mode {
        case unlock
        case setup(onComplete: (String) -> Void)
    }

    let mode: Mode
    @EnvironmentObject private var lockManager: AppLockManager
    @Environment(\.dismiss) private var dismiss

    @State private var enteredDigits: String = ""
    @State private var firstPasscode: String? = nil
    @State private var localError: String? = nil

    private var titleText: String {
        switch mode {
        case .unlock:
            return String(localized: "Shiori はロックされています")
        case .setup:
            return firstPasscode == nil ? String(localized: "新しいパスコード (4桁)") : String(localized: "確認のためもう一度入力")
        }
    }

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            VStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(Color.accentColor)
                Text(titleText)
                    .font(.title3.weight(.bold))
                if let msg = localError ?? lockManager.lastAuthError {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            // 4-dot indicator
            HStack(spacing: 18) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(index < enteredDigits.count ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(width: 16, height: 16)
                        .scaleEffect(index < enteredDigits.count ? 1.1 : 1.0)
                        .animation(.easeOut(duration: 0.12), value: enteredDigits.count)
                }
            }

            // Number pad
            VStack(spacing: 14) {
                ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                    HStack(spacing: 22) {
                        ForEach(row, id: \.self) { num in
                            keypadButton("\(num)") { appendDigit("\(num)") }
                        }
                    }
                }
                HStack(spacing: 22) {
                    if case .unlock = mode, lockManager.useBiometrics && lockManager.canUseBiometrics {
                        Button {
                            Task { await lockManager.authenticateWithBiometrics() }
                        } label: {
                            Image(systemName: lockManager.biometricTypeName == "Face ID" ? "faceid" : "touchid")
                                .font(.title2)
                                .frame(width: 72, height: 72)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                    } else if case .setup = mode {
                        Button("中止") {
                            dismiss()
                        }
                        .frame(width: 72, height: 72)
                    } else {
                        Color.clear.frame(width: 72, height: 72)
                    }

                    keypadButton("0") { appendDigit("0") }

                    Button {
                        if !enteredDigits.isEmpty { enteredDigits.removeLast() }
                    } label: {
                        Image(systemName: "delete.left.fill")
                            .font(.title2)
                            .frame(width: 72, height: 72)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .task {
            if case .unlock = mode {
                await lockManager.authenticateWithBiometrics()
            }
        }
    }

    private func keypadButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.title.weight(.medium))
                .frame(width: 72, height: 72)
                .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                .foregroundStyle(.primary)
        }
    }

    private func appendDigit(_ digit: String) {
        guard enteredDigits.count < 4 else { return }
        localError = nil
        enteredDigits.append(digit)
        if enteredDigits.count == 4 {
            handleComplete(enteredDigits)
        }
    }

    private func handleComplete(_ code: String) {
        switch mode {
        case .unlock:
            if !lockManager.verifyPasscode(code) {
                enteredDigits = ""
            }
        case .setup(let onComplete):
            if let first = firstPasscode {
                if first == code {
                    onComplete(code)
                    dismiss()
                } else {
                    localError = String(localized: "パスコードが一致しません。最初から入力してください。")
                    firstPasscode = nil
                    enteredDigits = ""
                }
            } else {
                firstPasscode = code
                enteredDigits = ""
            }
        }
    }
}

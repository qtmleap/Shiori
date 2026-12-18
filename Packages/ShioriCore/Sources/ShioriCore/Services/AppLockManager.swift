import Foundation
import LocalAuthentication

@MainActor
public final class AppLockManager: ObservableObject {
    private static let enabledKey = "shiori.lock.enabled"
    private static let biometricsKey = "shiori.lock.biometrics"
    private static let passcodeKeychainKey = "shiori.lock.passcode"

    @Published public var isLockEnabled: Bool {
        didSet { UserDefaults.standard.set(isLockEnabled, forKey: Self.enabledKey) }
    }
    @Published public var useBiometrics: Bool {
        didSet { UserDefaults.standard.set(useBiometrics, forKey: Self.biometricsKey) }
    }
    @Published public var isLocked: Bool = false
    @Published public var lastAuthError: String?

    public init() {
        let enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        let bio = UserDefaults.standard.object(forKey: Self.biometricsKey) as? Bool ?? true
        self.isLockEnabled = enabled
        self.useBiometrics = bio
        self.isLocked = enabled && Self.hasStoredPasscode()
    }

    public static func hasStoredPasscode() -> Bool {
        if let code = KeychainStore.load(forKey: passcodeKeychainKey), code.count == 4 {
            return true
        }
        return false
    }

    public var biometricTypeName: String {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return ShioriL10n.text("生体認証")
        }
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return ShioriL10n.text("生体認証")
        }
    }

    public var canUseBiometrics: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    public func setPasscode(_ code: String) {
        guard code.count == 4 else { return }
        KeychainStore.save(code, forKey: Self.passcodeKeychainKey)
        isLockEnabled = true
        isLocked = false
    }

    public func disableLock() {
        KeychainStore.delete(forKey: Self.passcodeKeychainKey)
        isLockEnabled = false
        isLocked = false
        lastAuthError = nil
    }

    public func lockIfNeeded() {
        if isLockEnabled && Self.hasStoredPasscode() {
            isLocked = true
        }
    }

    public func verifyPasscode(_ input: String) -> Bool {
        guard let stored = KeychainStore.load(forKey: Self.passcodeKeychainKey) else {
            isLocked = false
            return true
        }
        if stored == input {
            isLocked = false
            lastAuthError = nil
            return true
        } else {
            lastAuthError = ShioriL10n.text("パスコードが一致しません。")
            return false
        }
    }

    public func authenticateWithBiometrics() async {
        guard useBiometrics && canUseBiometrics else { return }
        let context = LAContext()
        context.localizedCancelTitle = ShioriL10n.text("パスコードを入力")
        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: ShioriL10n.text("Shiori の本棚をロック解除します")
            )
            if success {
                isLocked = false
                lastAuthError = nil
            }
        } catch {
            lastAuthError = nil
        }
    }
}

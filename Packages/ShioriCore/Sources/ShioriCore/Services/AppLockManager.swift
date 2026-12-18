import Foundation
import LocalAuthentication
import Observation

/// Biometric app lock manager backed by `LocalAuthentication` (`Face ID` / `Touch ID` / device passcode fallback).
@Observable
@MainActor
public final class AppLockManager {
    private static let enabledKey = "shiori.lock.enabled"
    private static let legacyBiometricsKey = "shiori.lock.biometrics"
    private static let legacyPasscodeKeychainKey = "shiori.lock.passcode"

    public private(set) var isLockEnabled: Bool {
        didSet { UserDefaults.standard.set(isLockEnabled, forKey: Self.enabledKey) }
    }
    public private(set) var isLocked: Bool = false
    public private(set) var isAuthenticating: Bool = false
    public var lastAuthError: String?
    /// Cached biometry type (LAContext evaluation is not free; it never changes during a session).
    @ObservationIgnored private lazy var cachedBiometryType: LABiometryType = {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        return context.biometryType
    }()

    public init() {
        // Clean up legacy custom 4-digit passcode storage if present
        KeychainStore.delete(forKey: Self.legacyPasscodeKeychainKey)
        UserDefaults.standard.removeObject(forKey: Self.legacyBiometricsKey)

        let enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        self.isLockEnabled = enabled
        self.isLocked = enabled
    }

    public var biometryType: LABiometryType {
        cachedBiometryType
    }

    public var biometricTypeName: String {
        switch biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return ShioriL10n.text("生体認証")
        }
    }

    public var biometricIconName: String {
        switch biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.shield"
        }
    }

    public var canAuthenticate: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    public func setLockEnabled(_ enabled: Bool) async -> Bool {
        guard enabled != isLockEnabled else { return true }
        guard !isAuthenticating else { return false }

        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            lastAuthError = error?.localizedDescription
                ?? ShioriL10n.text("このデバイスでは生体認証またはパスコードを利用できません。")
            return false
        }

        isAuthenticating = true
        lastAuthError = nil
        defer { isAuthenticating = false }

        let reason = enabled
            ? ShioriL10n.text("Shiori のアプリロックを有効にします")
            : ShioriL10n.text("Shiori のアプリロックを解除します")

        do {
            let success = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            if success {
                isLockEnabled = enabled
                if !enabled {
                    isLocked = false
                }
                return true
            }
            return false
        } catch let laError as LAError where laError.code == .userCancel || laError.code == .appCancel || laError.code == .systemCancel {
            return false
        } catch {
            lastAuthError = error.localizedDescription
            return false
        }
    }

    public func lockIfNeeded() {
        guard isLockEnabled, !isAuthenticating else { return }
        isLocked = true
    }

    public func unlock() async {
        guard isLocked, !isAuthenticating else { return }

        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isLocked = false
            return
        }

        isAuthenticating = true
        lastAuthError = nil
        defer { isAuthenticating = false }

        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: ShioriL10n.text("Shiori の本棚をロック解除します")
            )
            if success {
                isLocked = false
                lastAuthError = nil
            }
        } catch let laError as LAError where laError.code == .userCancel || laError.code == .appCancel || laError.code == .systemCancel {
            lastAuthError = nil
        } catch {
            lastAuthError = error.localizedDescription
        }
    }
}

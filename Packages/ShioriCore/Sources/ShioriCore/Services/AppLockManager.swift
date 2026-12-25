import Foundation
import LocalAuthentication
import Observation

/// Device-owner authentication used by `AppLockManager` (replaceable in tests).
@MainActor
public protocol BiometricAuthEvaluating {
    var biometryType: LABiometryType { get }
    /// User-facing reason when neither biometrics nor the device passcode is available; `nil` when usable.
    func unavailableReason() -> String?
    func evaluate(reason: String) async throws -> Bool
}

/// Production evaluator. Uses a fresh `LAContext` per call so an earlier success is never reused.
public struct LocalAuthenticationEvaluator: BiometricAuthEvaluating {
    public init() {}

    public var biometryType: LABiometryType {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType
    }

    public func unavailableReason() -> String? {
        var error: NSError?
        if LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) { return nil }
        return error?.localizedDescription ?? ShioriL10n.text("このデバイスでは生体認証またはパスコードを利用できません。")
    }

    public func evaluate(reason: String) async throws -> Bool {
        let context = LAContext()
        // Deallocating the context would dismiss the prompt.
        defer { withExtendedLifetime(context) {} }
        return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }
}

/// Biometric app lock manager backed by `LocalAuthentication` (`Face ID` / `Touch ID` / device passcode fallback).
@Observable
@MainActor
public final class AppLockManager {
    private static let enabledKey = "shiori.lock.enabled"
    private static let legacyBiometricsKey = "shiori.lock.biometrics"
    private static let legacyPasscodeKeychainKey = "shiori.lock.passcode"

    public private(set) var isLockEnabled: Bool {
        didSet { defaults.set(isLockEnabled, forKey: Self.enabledKey) }
    }

    public private(set) var isLocked: Bool = false
    public private(set) var isAuthenticating: Bool = false
    public var lastAuthError: String?
    /// Why the app cannot be unlocked right now (e.g. the device passcode was turned off). It stays locked meanwhile.
    public private(set) var authUnavailableReason: String?
    @ObservationIgnored private let authenticator: any BiometricAuthEvaluating
    @ObservationIgnored private let defaults: UserDefaults
    /// Cached biometry type (LAContext evaluation is not free; it never changes during a session).
    @ObservationIgnored private lazy var cachedBiometryType: LABiometryType = authenticator.biometryType

    public convenience init() {
        self.init(
            authenticator: LocalAuthenticationEvaluator(),
            defaults: .standard,
            clearLegacyPasscode: { KeychainStore.delete(forKey: Self.legacyPasscodeKeychainKey) },
        )
    }

    public init(
        authenticator: any BiometricAuthEvaluating,
        defaults: UserDefaults,
        clearLegacyPasscode: () -> Void,
    ) {
        self.authenticator = authenticator
        self.defaults = defaults
        // Clean up legacy custom 4-digit passcode storage if present
        clearLegacyPasscode()
        defaults.removeObject(forKey: Self.legacyBiometricsKey)

        let enabled = defaults.bool(forKey: Self.enabledKey)
        isLockEnabled = enabled
        isLocked = enabled
    }

    public var biometryType: LABiometryType {
        cachedBiometryType
    }

    public var biometricTypeName: String {
        switch biometryType {
            case .faceID: "Face ID"
            case .touchID: "Touch ID"
            case .opticID: "Optic ID"
            default: ShioriL10n.text("生体認証")
        }
    }

    public var biometricIconName: String {
        switch biometryType {
            case .faceID: "faceid"
            case .touchID: "touchid"
            case .opticID: "opticid"
            default: "lock.shield"
        }
    }

    public var isAuthUnavailable: Bool { authUnavailableReason != nil }

    public var canAuthenticate: Bool {
        authenticator.unavailableReason() == nil
    }

    public func setLockEnabled(_ enabled: Bool) async -> Bool {
        guard enabled != isLockEnabled else { return true }
        guard !isAuthenticating else { return false }

        if let reason = authenticator.unavailableReason() {
            lastAuthError = reason
            return false
        }

        isAuthenticating = true
        lastAuthError = nil
        defer { isAuthenticating = false }

        let reason = enabled
            ? ShioriL10n.text("Shiori のアプリロックを有効にします")
            : ShioriL10n.text("Shiori のアプリロックを解除します")

        do {
            let success = try await authenticator.evaluate(reason: reason)
            if success {
                isLockEnabled = enabled
                if !enabled {
                    isLocked = false
                }
                return true
            }
            return false
        } catch let laError as LAError where Self.isUserCancellation(laError) {
            return false
        } catch {
            lastAuthError = error.localizedDescription
            return false
        }
    }

    private static func isUserCancellation(_ error: LAError) -> Bool {
        error.code == .userCancel || error.code == .appCancel || error.code == .systemCancel
    }

    /// Also locks while an authentication is in flight: only its success may unlock, so backgrounding during a
    /// "disable lock" prompt that is then cancelled leaves the app locked.
    public func lockIfNeeded() {
        guard isLockEnabled else { return }
        isLocked = true
    }

    /// Only a successful authentication unlocks. Without any means to authenticate the app stays locked; the user can
    /// set a device passcode and try again, or erase the library (`LibraryStore.performEmergencyLockReset()`).
    public func unlock() async {
        guard isLocked, !isAuthenticating else { return }

        authUnavailableReason = authenticator.unavailableReason()
        if let authUnavailableReason {
            lastAuthError = authUnavailableReason
            return
        }

        isAuthenticating = true
        lastAuthError = nil
        defer { isAuthenticating = false }

        do {
            let success = try await authenticator.evaluate(reason: ShioriL10n.text("Shiori の本棚をロック解除します"))
            if success {
                isLocked = false
                lastAuthError = nil
            }
        } catch let laError as LAError where Self.isUserCancellation(laError) {
            lastAuthError = nil
        } catch {
            lastAuthError = error.localizedDescription
        }
    }

    /// Turns the lock off without authentication. Only call this after `LibraryStore.performEmergencyLockReset()`
    /// returned without throwing, i.e. when there is nothing left to protect.
    public func disableLockAfterDataWipe() {
        isLockEnabled = false
        isLocked = false
        authUnavailableReason = nil
        lastAuthError = nil
    }
}

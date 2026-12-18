import Foundation
import KeychainAccess

/// Thin wrapper around MIT-licensed `KeychainAccess`.
public enum KeychainStore {
    private static let keychain = Keychain(service: "jp.qleap.shiori.keychain")
        .accessibility(.afterFirstUnlockThisDeviceOnly)

    @discardableResult
    public static func save(_ value: String, forKey key: String) -> Bool {
        do {
            try keychain.set(value, key: key)
            return true
        } catch {
            return false
        }
    }

    public static func load(forKey key: String) -> String? {
        try? keychain.get(key)
    }

    @discardableResult
    public static func delete(forKey key: String) -> Bool {
        do {
            try keychain.remove(key)
            return true
        } catch {
            return false
        }
    }
}

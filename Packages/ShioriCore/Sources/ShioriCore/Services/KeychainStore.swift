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

    /// Deletes the value and confirms that it is gone. Only a missing item counts as gone; every other Keychain error
    /// (e.g. a locked Keychain) is thrown, because the value may still be there.
    public static func erase(forKey key: String) throws {
        try keychain.remove(key)
        guard try keychain.get(key) == nil else { throw JellyfinError.credentialsNotErased }
    }
}

import Foundation
import JellyfinSDK

/// The app's Keychain entries, kept by the SDK's `SecureKeychainSecretStore.shiori`: service
/// `jp.qleap.shiori.keychain`, readable after the first unlock, this device only. Both are what earlier versions used,
/// so their entries are found.
public enum KeychainStore {
    private static let secrets = SecureKeychainSecretStore.shiori

    @discardableResult
    public static func save(_ value: String, forKey key: String) -> Bool {
        do {
            try secrets.set(value, forKey: key)
            return true
        } catch {
            return false
        }
    }

    public static func load(forKey key: String) -> String? {
        try? secrets.string(forKey: key)
    }

    @discardableResult
    public static func delete(forKey key: String) -> Bool {
        do {
            try secrets.remove(key)
            return true
        } catch {
            return false
        }
    }

    /// Deletes the value and confirms that it is gone. Only a missing item counts as gone; every other Keychain error
    /// (e.g. a locked Keychain) is thrown, because the value may still be there.
    public static func erase(forKey key: String) throws {
        do {
            try secrets.erase(key)
        } catch {
            throw JellyfinError.credentialsNotErased
        }
    }
}

import Foundation
import JellyfinSDK
import Security

/// Outcome of reading one Keychain entry. Only `notFound` means that there is no value: after `error` (e.g.
/// `errSecInteractionNotAllowed` before the first unlock) it may still be there.
public enum KeychainReadResult: Equatable, Sendable {
    case found(String)
    case notFound
    case error(OSStatus)

    public var value: String? {
        if case let .found(value) = self {
            return value
        }
        return nil
    }
}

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

    /// `nil` also when the entry could not be read; `read(forKey:)` tells the two apart.
    public static func load(forKey key: String) -> String? {
        read(forKey: key).value
    }

    public static func read(forKey key: String) -> KeychainReadResult {
        readResult { try secrets.string(forKey: key) }
    }

    /// The Keychain errors of the SDK carry their `OSStatus` as the error code.
    static func readResult(of read: () throws -> String?) -> KeychainReadResult {
        do {
            return try read().map(KeychainReadResult.found) ?? .notFound
        } catch {
            let status = OSStatus(truncatingIfNeeded: (error as NSError).code)
            return status == errSecItemNotFound ? .notFound : .error(status)
        }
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

import Foundation

/// Access token storage used by `JellyfinClient` (replaceable in tests).
public protocol JellyfinCredentialStoring: Sendable {
    /// Returns `false` when the value was not stored; an older value may then still be present.
    func save(_ value: String, forKey key: String) -> Bool
    func load(forKey key: String) -> String?
    /// Like `load(forKey:)`, but tells a missing value from one that could not be read.
    func read(forKey key: String) -> KeychainReadResult
    @discardableResult
    func delete(forKey key: String) -> Bool
    /// Deletes the value and confirms that it is gone. Throws whenever that is not certain.
    func erase(forKey key: String) throws
}

extension JellyfinCredentialStoring {
    /// For stores that cannot tell the difference.
    public func read(forKey key: String) -> KeychainReadResult {
        load(forKey: key).map(KeychainReadResult.found) ?? .notFound
    }
}

public struct KeychainCredentialStore: JellyfinCredentialStoring {
    public init() {}

    public func save(_ value: String, forKey key: String) -> Bool {
        KeychainStore.save(value, forKey: key)
    }

    public func load(forKey key: String) -> String? {
        KeychainStore.load(forKey: key)
    }

    public func read(forKey key: String) -> KeychainReadResult {
        KeychainStore.read(forKey: key)
    }

    public func delete(forKey key: String) -> Bool {
        KeychainStore.delete(forKey: key)
    }

    public func erase(forKey key: String) throws {
        try KeychainStore.erase(forKey: key)
    }
}

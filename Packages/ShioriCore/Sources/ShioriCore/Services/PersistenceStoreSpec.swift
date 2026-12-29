import CoreData
import Foundation
import SwiftData

/// Where the library database lives. Resolved once per `LibraryStore`, so recovery reopens exactly the same place.
public enum PersistenceStoreSpec: Sendable, Equatable {
    /// SwiftData's standard location for the app's store.
    case defaultStore(url: URL)
    case customURL(URL)
    case inMemory

    static let storeName = "ShioriStore"

    public static var appDefault: PersistenceStoreSpec {
        .defaultStore(url: ModelConfiguration(
            storeName,
            schema: ShioriPersistenceSchema.schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none,
        ).url)
    }

    /// Describes an already open container.
    init(container: ModelContainer) {
        guard let configuration = container.configurations.first, !configuration.isStoredInMemoryOnly else {
            self = .inMemory
            return
        }
        self = .customURL(configuration.url)
    }

    /// `nil` when nothing is on disk.
    var storeURL: URL? {
        switch self {
            case let .defaultStore(url), let .customURL(url): url
            case .inMemory: nil
        }
    }
}

/// Why the library database could not be used.
public enum PersistenceFailureKind: Sendable, Equatable {
    /// The data is intact but this app version cannot convert it. It must never be discarded.
    case migrationError
    case unreadableStore

    private static let migrationErrorCodes = 134_100 ... 134_599

    init(_ error: any Error, storeURL: URL?) {
        let chain = Self.underlyingErrors(of: error)
        if chain.contains(where: { $0.domain == NSCocoaErrorDomain && Self.migrationErrorCodes.contains($0.code) }) {
            self = .migrationError
        } else if error is SwiftDataError, !chain.contains(where: { $0.domain == NSSQLiteErrorDomain }),
                  let storeURL, Self.isReadableStore(at: storeURL)
        {
            // SwiftData hides the reason. A store whose header Core Data can still read is not corrupt.
            self = .migrationError
        } else {
            self = .unreadableStore
        }
    }

    private static func underlyingErrors(of error: any Error) -> [NSError] {
        var result: [NSError] = []
        var next: NSError? = error as NSError
        while let current = next, result.count < 10 {
            result.append(current)
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }

    private static func isReadableStore(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: NSSQLiteStoreType, at: url)
        return metadata?[NSStoreModelVersionHashesKey] != nil
    }
}

public enum PersistenceRecoveryError: LocalizedError, Equatable, Sendable {
    /// The database is not corrupt, or was never found to be.
    case resetNotAllowed
    /// Another recovery is still running.
    case busy
    case filesNotErased

    public var errorDescription: String? {
        switch self {
            case .resetNotAllowed: ShioriL10n.text("このデータベースは初期化できません。")
            case .busy: ShioriL10n.text("データベースの復旧処理を実行中です。")
            case .filesNotErased: ShioriL10n.text("一部のデータを削除できませんでした。")
        }
    }
}

/// The SQLite files of one closed store, handled as a unit.
struct PersistentStoreFiles {
    let storeURL: URL
    /// Test seam: make moving a file fail.
    var move: (_ source: URL, _ destination: URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }

    private var existingFiles: [URL] {
        ["", "-wal", "-shm"].map { URL(fileURLWithPath: storeURL.path + $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Moves the files into a new directory below `root` and returns it. Either all of them move or none.
    func backUp(into root: URL, now: Date = Date()) throws -> URL {
        let timestamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        var directory = root.appendingPathComponent("\(timestamp)-\(UUID().uuidString)", isDirectory: true)
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        let manager = FileManager.default
        var moved: [(source: URL, destination: URL)] = []
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: protection)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            for source in existingFiles {
                let destination = directory.appendingPathComponent(source.lastPathComponent)
                try move(source, destination)
                moved.append((source, destination))
                try manager.setAttributes(protection, ofItemAtPath: destination.path)
            }
        } catch {
            for (source, destination) in moved.reversed() {
                try? manager.moveItem(at: destination, to: source)
            }
            // Never delete a copy that could not be moved back.
            if (try? manager.contentsOfDirectory(atPath: directory.path))?.isEmpty == true {
                try? manager.removeItem(at: directory)
            }
            throw error
        }
        return directory
    }

    func erase() throws {
        for file in existingFiles {
            try FileManager.default.removeItem(at: file)
        }
        guard existingFiles.isEmpty else { throw PersistenceRecoveryError.filesNotErased }
    }
}

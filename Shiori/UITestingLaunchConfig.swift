import Foundation
import ShioriCore
import SwiftUI

/// Launch arguments that put the app into an isolated state for `ShioriUITests`.
///
/// `--uitesting` is the master switch; every other argument is ignored without it. Nothing under UI testing touches
/// `UserDefaults.standard`, the Keychain, `Documents/`, the app's database or the network. Release builds never read
/// the arguments (`current` is always `nil`).
struct UITestingLaunchConfig: Equatable {
    enum Argument: String {
        case enabled = "--uitesting"
        /// Starts from nothing: removes the UI test defaults, books and database.
        case reset = "--uitesting-reset"
        case skipOnboarding = "--uitesting-skip-onboarding"
        /// Adds the sample books on launch. Also skips onboarding, unless `--uitesting-show-onboarding` is passed.
        case seedSamples = "--uitesting-seed-samples"
        case showOnboarding = "--uitesting-show-onboarding"
        /// Signs into a Jellyfin server that does not exist, in memory only. Together with `seedSamples`, that account
        /// also owns one downloaded book.
        case mockSession = "--uitesting-mock-session"
        /// Keeps the database on disk (in `tmp/`), so that it survives a relaunch.
        case persistentStore = "--uitesting-persistent-store"
        /// Launches with an unreadable database on disk (in `tmp/`), so that the recovery screen shows.
        case corruptedStore = "--uitesting-corrupted-store"
        /// Dark theme and dark reader background.
        case darkMode = "--uitesting-dark-mode"
        case webtoonLayout = "--uitesting-layout-webtoon"
    }

    private let arguments: Set<String>

    /// `nil` when the app was not launched for UI testing.
    static var current: UITestingLaunchConfig? {
        #if DEBUG
        UITestingLaunchConfig(arguments: ProcessInfo.processInfo.arguments)
        #else
        nil
        #endif
    }

    #if DEBUG
    init?(arguments: [String]) {
        guard arguments.contains(Argument.enabled.rawValue) else { return nil }
        self.arguments = Set(arguments)
    }

    func contains(_ argument: Argument) -> Bool {
        arguments.contains(argument.rawValue)
    }
    #endif
}

#if DEBUG
extension UITestingLaunchConfig {
    private static let defaultsSuiteName = "shiori.uitesting"
    private static let onboardingKey = "shiori.hasCompletedOnboarding"

    private static func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }

    private static var booksDirectory: URL {
        temporaryURL("shiori-uitesting-books")
    }

    private static var storeDirectory: URL {
        temporaryURL("shiori-uitesting-store")
    }

    private static var backupsDirectory: URL {
        temporaryURL("shiori-uitesting-backups")
    }

    private static var legacyStateURL: URL {
        temporaryURL("shiori-uitesting-legacy.json")
    }

    /// Stands in for `UserDefaults.standard`. The suite name is valid, so this is never `nil`.
    @MainActor static let defaults = UserDefaults(suiteName: defaultsSuiteName)!

    @MainActor
    func makeDependencies() -> ShioriDependencies {
        if contains(.reset) {
            eraseState()
        }
        let defaults = Self.defaults
        if contains(.skipOnboarding) || (contains(.seedSamples) && !contains(.showOnboarding)) {
            defaults.set(true, forKey: Self.onboardingKey)
        }

        let client = JellyfinClient(restorePersistedSession: false, persistSession: false, defaults: defaults)
        if contains(.mockSession) {
            // Before the library exists, so that it is bound to this account from the start.
            try? client.saveSession(Self.mockSession(deviceId: client.deviceId), token: "uitest-token")
        }
        let downloads = DownloadManager(booksDirectory: Self.booksDirectory)
        if seedsRemoteBook {
            Self.writeRemoteBookRow(ownedBy: Self.mockSession(deviceId: client.deviceId))
        }
        let library = makeLibraryStore(client: client, downloads: downloads, defaults: defaults)
        if contains(.webtoonLayout) {
            library.settingsStore.settings.layoutMode = .webtoon
        }
        if contains(.darkMode) {
            library.settingsStore.shelfAppearance = .walnut
            library.settingsStore.settings.backgroundBrightnessDark = true
        }

        return ShioriDependencies(
            jellyfinClient: client,
            downloadManager: downloads,
            libraryStore: library,
            lockManager: AppLockManager(
                authenticator: LocalAuthenticationEvaluator(),
                defaults: defaults,
                clearLegacyPasscode: {},
            ),
            // Nothing on sale, so the App Store is never asked.
            tipJarOptions: [],
        )
    }

    /// Work that needs the running app.
    @MainActor
    func prepare(_ library: LibraryStore) async {
        // Before the samples: once those are on the shelf, the remote book has its file as well.
        if seedsRemoteBook {
            await Self.installRemoteBookFile(in: library.downloadManager)
        }
        if contains(.seedSamples) {
            await library.seedSampleEPUBsAsync()
        }
    }

    @MainActor
    private func makeLibraryStore(
        client: JellyfinClient,
        downloads: DownloadManager,
        defaults: UserDefaults,
    ) -> LibraryStore {
        let isCorrupted = contains(.corruptedStore)
        let isPersistent = contains(.persistentStore) || isCorrupted
        let storeURL = Self.storeDirectory.appendingPathComponent("Shiori.store")
        if isPersistent {
            try? FileManager.default.createDirectory(at: Self.storeDirectory, withIntermediateDirectories: true)
        }
        if isCorrupted {
            Self.writeUnreadableStore(at: storeURL)
        }
        let library = LibraryStore(
            jellyfinClient: client,
            downloadManager: downloads,
            inMemoryStore: !isPersistent,
            defaults: defaults,
            legacyStateURL: Self.legacyStateURL,
            storeSpec: isPersistent ? .customURL(storeURL) : .inMemory,
        )
        library.setCorruptedStoreBackupsDirectoryForTesting(Self.backupsDirectory)
        return library
    }

    /// Not a SQLite file, so opening it fails as `PersistenceFailureKind.unreadableStore`, which offers the reset.
    private static func writeUnreadableStore(at storeURL: URL) {
        let files = [
            ("", Data(repeating: 0xA5, count: 8192)),
            ("-wal", Data("wal".utf8)),
            ("-shm", Data("shm".utf8)),
        ]
        for (suffix, contents) in files {
            try? contents.write(to: URL(fileURLWithPath: storeURL.path + suffix))
        }
    }

    @MainActor
    private func eraseState() {
        Self.defaults.removePersistentDomain(forName: Self.defaultsSuiteName)
        for url in [Self.booksDirectory, Self.storeDirectory, Self.backupsDirectory, Self.legacyStateURL] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// `.invalid` never resolves (RFC 2606), so no request can leave the device.
    private static func mockSession(deviceId: String) -> JellyfinServerSession {
        JellyfinServerSession(
            serverURL: "https://uitest.invalid",
            serverName: "UI Test Server",
            serverId: "uitest-server",
            userId: "uitest-user",
            username: "uitest",
            deviceId: deviceId,
        )
    }
}

// MARK: - Downloaded Remote Book

extension UITestingLaunchConfig {
    private static let remoteBookId = "jf-uitest-remote-1"
    private static let remoteBookFileName = "\(remoteBookId).epub"
    /// Its pages stand in for the downloaded file.
    private static let remoteBookSample = SampleEPUBGenerator.defaultSamples[1]

    private var seedsRemoteBook: Bool {
        contains(.mockSession) && contains(.seedSamples)
    }

    /// Hands the library a book of the account through the migration of the JSON library of early versions: the only way
    /// to add a Jellyfin book without a server. Call before the library exists.
    private static func writeRemoteBookRow(ownedBy session: JellyfinServerSession) {
        let book = MangaItem(
            id: remoteBookId,
            title: "Remote Downloaded Book",
            source: .jellyfin,
            jellyfinItemId: "uitest-remote-1",
            serverURL: session.serverURL,
            localFileName: remoteBookFileName,
            fileExtension: "epub",
            totalPages: remoteBookSample.pageCount,
            jellyfinServerId: session.serverId,
            jellyfinUserId: session.userId,
        )
        do {
            try JSONEncoder().encode(["books": [book]]).write(to: legacyStateURL, options: .atomic)
        } catch {
            assertionFailure("The remote book could not be seeded: \(error)")
        }
    }

    @MainActor
    private static func installRemoteBookFile(in downloads: DownloadManager) async {
        let destination = downloads.booksDirectory.appendingPathComponent(remoteBookFileName)
        let sample = remoteBookSample
        do {
            try await Task.detached(priority: .userInitiated) {
                guard !FileManager.default.fileExists(atPath: destination.path) else { return }
                // Moved into place when complete, so a scan of the directory never finds half a book.
                let temporary = temporaryURL("shiori-uitesting-\(UUID().uuidString).epub")
                defer { try? FileManager.default.removeItem(at: temporary) }
                try SampleEPUBGenerator.generateEPUB(spec: sample, at: temporary)
                try FileManager.default.moveItem(at: temporary, to: destination)
            }.value
            downloads.registerLocalFile(named: remoteBookFileName, bookId: remoteBookId)
        } catch {
            assertionFailure("The file of the remote book could not be created: \(error)")
        }
    }
}

/// Invisible counter of committed database transactions. A UI test waits for it to change before it kills the app.
struct UITestingPersistenceBadge: View {
    @State private var commitCount = 0

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("uitesting.persistence.commits")
            .accessibilityValue(String(commitCount))
            .onReceive(NotificationCenter.default.publisher(for: LibraryStore.debugPersistenceSettledNotification)) { _ in
                commitCount += 1
            }
    }
}
#endif

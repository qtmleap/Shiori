@testable import ShioriCore
import UIKit
import XCTest

/// Erasing reports success only when it has checked that nothing is left.
@MainActor
final class VerifiedErasureTests: LibrarySandboxTestCase {
    private func assertCredentialsNotErased(_ erase: () async throws -> Void, line: UInt = #line) async {
        do {
            try await erase()
            XCTFail("the login may still be stored", line: line)
        } catch {
            guard case JellyfinError.credentialsNotErased = error else { return XCTFail("\(error)", line: line) }
        }
    }

    // MARK: Login

    func testUnreadableKeychainIsNotAnEmptyOne() async throws {
        let sandbox = try makeSandbox()
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        sandbox.credentials.setReadsFail(true)
        XCTAssertNil(sandbox.credentials.load(forKey: JellyfinClient.tokenKeychainKey), "looks like a missing value")

        await assertCredentialsNotErased { try await store.performEmergencyLockReset() }
        XCTAssertFalse(store.jellyfinClient.isConnected)

        sandbox.credentials.setReadsFail(false)
        try await store.performEmergencyLockReset()
        XCTAssertTrue(sandbox.credentials.values.isEmpty)
    }

    func testClearingAnAccountReportsARemainingLoginAndCanBeRepeated() async throws {
        let sandbox = try makeSandbox()
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        sandbox.credentials.setFailures(saves: false, deletes: true)

        await assertCredentialsNotErased { try await store.signOutAndClearRemoteAccountData() }
        XCTAssertFalse(store.jellyfinClient.isConnected)
        XCTAssertFalse(sandbox.credentials.values.isEmpty)

        sandbox.credentials.setFailures(saves: false, deletes: false)
        try await store.signOutAndClearRemoteAccountData()
        XCTAssertTrue(sandbox.credentials.values.isEmpty)
    }

    // MARK: Covers

    private func cachesDirectory(_ name: String) -> URL {
        let directory = URL.cachesDirectory.appendingPathComponent(name, isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    func testCoversThatStayOnDiskAreReported() async throws {
        let name = "erasure-tests-\(UUID().uuidString)"
        let directory = cachesDirectory(name)
        let cache = CoverImageCache(name: name, sessionConfiguration: .ephemeral)
        let image = try XCTUnwrap(UIImage(data: DownloadFixtures.png(.red)))
        await cache.storeOnDisk(image, forKey: "book", generation: cache.generation).value
        cache.flushDiskCache()
        let manager = FileManager.default
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path).count, 1)

        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        XCTAssertThrowsError(try cache.eraseEverything())
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path).count, 1)

        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try Data().write(to: directory.appendingPathComponent(".hidden"))
        try cache.eraseEverything()
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path), [])
        XCTAssertNil(cache.cachedImage(forKey: "book"))
    }

    func testCacheThatCouldNotBeOpenedIsCheckedToo() throws {
        let name = "erasure-tests-\(UUID().uuidString)"
        let directory = cachesDirectory(name)
        try Data("not a directory".utf8).write(to: directory)
        let cache = CoverImageCache(name: name, sessionConfiguration: .ephemeral)
        XCTAssertNil(cache.diskCache)
        XCTAssertThrowsError(try cache.eraseEverything())

        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("cover".utf8).write(to: directory.appendingPathComponent("cover"))
        try cache.eraseEverything()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }
}

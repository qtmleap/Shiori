import LocalAuthentication
@testable import ShioriCore
import XCTest

@MainActor
final class AppLockManagerTests: XCTestCase {
    private var defaults = UserDefaults()
    private var authenticator = FakeAuthenticator()

    override func setUp() async throws {
        let suite = "app-lock-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        authenticator = FakeAuthenticator()
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
    }

    /// A fresh manager over the same storage, i.e. a cold launch.
    private func launch() -> AppLockManager {
        AppLockManager(authenticator: authenticator, defaults: defaults, clearLegacyPasscode: {})
    }

    private func launchWithLockEnabled() -> AppLockManager {
        defaults.set(true, forKey: "shiori.lock.enabled")
        return launch()
    }

    /// Runs `operation` until its prompt is showing, performs `whilePending`, then answers the prompt.
    private func run<T: Sendable>(
        _ operation: @escaping @MainActor () async -> T,
        answering result: Result<Bool, Error>,
        whilePending: () async -> Void = {},
    ) async -> T {
        let prompted = expectation(description: "prompt shown")
        authenticator.onPrompt = { prompted.fulfill() }
        let task = Task { await operation() }
        await fulfillment(of: [prompted], timeout: 30)
        await whilePending()
        authenticator.answer(result)
        return await task.value
    }

    func testColdLaunchLocksOnlyWhenEnabled() {
        XCTAssertFalse(launch().isLocked)

        let manager = launchWithLockEnabled()
        XCTAssertTrue(manager.isLockEnabled)
        XCTAssertTrue(manager.isLocked)
    }

    func testLaunchClearsLegacyPasscodeStorage() {
        defaults.set(true, forKey: "shiori.lock.biometrics")
        var clearCount = 0
        _ = AppLockManager(authenticator: authenticator, defaults: defaults, clearLegacyPasscode: { clearCount += 1 })
        XCTAssertEqual(clearCount, 1)
        XCTAssertNil(defaults.object(forKey: "shiori.lock.biometrics"))
    }

    func testSuccessfulUnlockThenBackgroundLocksAgain() async {
        let manager = launchWithLockEnabled()
        await run({ await manager.unlock() }, answering: .success(true))
        XCTAssertFalse(manager.isLocked)
        XCTAssertFalse(manager.isAuthenticating)

        manager.lockIfNeeded()
        XCTAssertTrue(manager.isLocked)
    }

    func testCancelledOrFailedUnlockStaysLockedAndCanBeRetried() async {
        let manager = launchWithLockEnabled()

        await run({ await manager.unlock() }, answering: .failure(LAError(.authenticationFailed)))
        XCTAssertTrue(manager.isLocked)
        XCTAssertNotNil(manager.lastAuthError)

        await run({ await manager.unlock() }, answering: .failure(LAError(.userCancel)))
        XCTAssertTrue(manager.isLocked)
        XCTAssertNil(manager.lastAuthError, "cancelling is not an error")

        await run({ await manager.unlock() }, answering: .success(false))
        XCTAssertTrue(manager.isLocked)

        await run({ await manager.unlock() }, answering: .success(true))
        XCTAssertFalse(manager.isLocked)
    }

    func testOverlappingUnlocksShareOneEvaluation() async {
        let manager = launchWithLockEnabled()
        await run({ await manager.unlock() }, answering: .success(true), whilePending: {
            XCTAssertTrue(manager.isAuthenticating)
            await manager.unlock()
            XCTAssertTrue(manager.isLocked, "the coalesced call must not unlock by itself")
        })
        XCTAssertEqual(authenticator.evaluationCount, 1)
        XCTAssertFalse(manager.isLocked)
    }

    func testEnablingPersistsOnlyAfterSuccess() async {
        let manager = launch()
        let cancelled = await run({ await manager.setLockEnabled(true) }, answering: .failure(LAError(.userCancel)))
        XCTAssertFalse(cancelled)
        XCTAssertFalse(launch().isLockEnabled)

        let enabled = await run({ await manager.setLockEnabled(true) }, answering: .success(true))
        XCTAssertTrue(enabled)
        XCTAssertFalse(manager.isLocked)
        XCTAssertTrue(launch().isLocked)
    }

    func testBackgroundingDuringUnsuccessfulDisableEndsLocked() async {
        let outcomes: [Result<Bool, Error>] = [
            .failure(LAError(.userCancel)),
            .failure(LAError(.systemCancel)),
            .failure(LAError(.authenticationFailed)),
            .success(false),
        ]
        for outcome in outcomes {
            let manager = launchWithLockEnabled()
            await run({ await manager.unlock() }, answering: .success(true))
            XCTAssertFalse(manager.isLocked)

            let disabled = await run({ await manager.setLockEnabled(false) }, answering: outcome, whilePending: {
                manager.lockIfNeeded()
            })
            XCTAssertFalse(disabled)
            XCTAssertTrue(manager.isLocked, "\(outcome)")
            XCTAssertTrue(manager.isLockEnabled, "\(outcome)")
        }
    }

    func testCancelledDisableWithoutBackgroundingStaysUnlocked() async {
        let manager = launchWithLockEnabled()
        await run({ await manager.unlock() }, answering: .success(true))

        let disabled = await run({ await manager.setLockEnabled(false) }, answering: .failure(LAError(.userCancel)))
        XCTAssertFalse(disabled)
        XCTAssertFalse(manager.isLocked)
        XCTAssertTrue(manager.isLockEnabled)
    }

    func testSuccessfulDisableUnlocksEvenAfterBackgrounding() async {
        let manager = launchWithLockEnabled()
        await run({ await manager.unlock() }, answering: .success(true))

        let disabled = await run({ await manager.setLockEnabled(false) }, answering: .success(true), whilePending: {
            manager.lockIfNeeded()
        })
        XCTAssertTrue(disabled)
        XCTAssertFalse(manager.isLocked)
        XCTAssertFalse(launch().isLockEnabled)
    }
}

/// Suspends each evaluation until the test answers it.
@MainActor
private final class FakeAuthenticator: BiometricAuthEvaluating {
    private struct UnexpectedOverlap: Error {}

    let biometryType = LABiometryType.faceID
    var onPrompt: () -> Void = {}
    private(set) var evaluationCount = 0
    private var pending: CheckedContinuation<Bool, Error>?

    nonisolated init() {}

    func unavailableReason() -> String? {
        nil
    }

    func evaluate(reason _: String) async throws -> Bool {
        evaluationCount += 1
        // Fails instead of hanging the test when calls are not coalesced.
        guard pending == nil else { throw UnexpectedOverlap() }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            onPrompt()
        }
    }

    func answer(_ result: Result<Bool, Error>) {
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }
}

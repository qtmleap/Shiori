import LocalAuthentication
import QuantumLeapUI
@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

/// Device-owner authentication the test opens and closes at will.
@MainActor
final class FakeAuthenticator: BiometricAuthEvaluating {
    var succeeds = true
    private(set) var evaluations = 0

    let biometryType: LABiometryType = .faceID

    func unavailableReason() -> String? {
        nil
    }

    func evaluate(reason _: String) async throws -> Bool {
        evaluations += 1
        return succeeds
    }
}

/// Drives the `scenePhase` that the hosted `RootView` observes.
@Observable
@MainActor
final class ScenePhaseModel {
    var phase: ScenePhase = .active
}

struct PhasedHost<Content: View>: View {
    let model: ScenePhaseModel
    let content: Content

    var body: some View {
        content.environment(\.scenePhase, model.phase)
    }
}

/// Real `RootView` in a real window: in-memory library, temporary files, private defaults, no network or Keychain.
@MainActor
final class LockHostFixture {
    let suiteName = "applock-ui-\(UUID().uuidString)"
    let defaults: UserDefaults
    let directory: URL
    let authenticator = FakeAuthenticator()
    let lockManager: AppLockManager
    let jellyfin: JellyfinClient
    let downloads: DownloadManager
    let library: LibraryStore
    let book: MangaItem
    let scene: UIWindowScene
    let window: UIWindow
    let scenePhase = ScenePhaseModel()
    private var presenter: AppLockWindowPresenter?
    /// The hosted reader raises this process-wide limit.
    private let pixelLimit = EPUBDocument.defaultPageMaxPixelDimension

    init(lockEnabled: Bool = true) throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set(lockEnabled, forKey: "shiori.lock.enabled")
        defaults.set(true, forKey: "shiori.hasCompletedOnboarding")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        lockManager = AppLockManager(authenticator: authenticator, defaults: defaults, clearLegacyPasscode: {})
        jellyfin = JellyfinClient(restorePersistedSession: false)
        downloads = DownloadManager(booksDirectory: directory)
        library = LibraryStore(jellyfinClient: jellyfin, downloadManager: downloads, inMemoryStore: true)

        let spec = SampleEPUBGenerator.defaultSamples[0]
        let fileName = "\(suiteName).epub"
        try SampleEPUBGenerator.generateEPUB(spec: spec, at: directory.appendingPathComponent(fileName))
        book = MangaItem(id: suiteName, title: spec.title, localFileName: fileName)
        library.books = [book]

        scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
    }

    var coverWindow: UIWindow? {
        scene.windows.first { $0.accessibilityIdentifier == AppLockWindowPresenter.windowIdentifier && !$0.isHidden }
    }

    func host(_ view: some View) {
        let root = view
            .environment(library)
            .environment(library.catalog)
            .environment(library.readingState)
            .environment(library.settingsStore)
            .environment(downloads)
            .environment(jellyfin)
            .environment(lockManager)
            .environment(TipJarStore(options: []))
            .environment(\.coverSourceResolver, CoverSourceResolver(downloadManager: downloads, jellyfinClient: jellyfin))
            .defaultAppStorage(defaults)
        window.rootViewController = UIHostingController(rootView: PhasedHost(model: scenePhase, content: root))
        window.makeKeyAndVisible()
    }

    func attach(_ presenter: AppLockWindowPresenter) {
        self.presenter = presenter
        presenter.attach(to: scene, lockManager: lockManager, settingsStore: library.settingsStore)
    }

    func tearDown() async {
        // Never leave a lock window over later tests.
        authenticator.succeeds = true
        await lockManager.unlock()
        presenter?.detach()
        _ = await wait("cover window removal") { coverWindow == nil }
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        EPUBDocument.defaultPageMaxPixelDimension = pixelLimit
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool,
    ) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
        return false
    }
}

private func pageContainer(in controller: UIViewController) -> UIPageViewController? {
    if let pages = controller as? UIPageViewController {
        return pages
    }
    return controller.children.lazy.compactMap { pageContainer(in: $0) }.first
}

@MainActor
final class AppLockUITests: XCTestCase {
    /// Teardown is registered up front, so a failing `XCTUnwrap` never leaves a lock window over later tests.
    private func makeFixture() throws -> LockHostFixture {
        let fixture = try LockHostFixture()
        addTeardownBlock { @MainActor in await fixture.tearDown() }
        return fixture
    }

    private func assertCovers(
        _ fixture: LockHostFixture, file: StaticString = #filePath, line: UInt = #line,
    ) {
        guard let cover = fixture.coverWindow else {
            return XCTFail("No visible lock window", file: file, line: line)
        }
        XCTAssertFalse(cover === fixture.window, file: file, line: line)
        XCTAssertGreaterThan(cover.windowLevel, .alert, file: file, line: line)
        let topmost = fixture.scene.windows.filter { !$0.isHidden }.map(\.windowLevel.rawValue).max()
        XCTAssertEqual(topmost, cover.windowLevel.rawValue, file: file, line: line)
        XCTAssertEqual(cover.bounds.size, fixture.scene.coordinateSpace.bounds.size, file: file, line: line)
        let center = CGPoint(x: cover.bounds.midX, y: cover.bounds.midY)
        XCTAssertNotNil(cover.hitTest(center, with: nil), "The cover must swallow touches", file: file, line: line)
        XCTAssertTrue(cover.accessibilityViewIsModal, file: file, line: line)
    }

    func testLockCoversOpenReaderAndSheetAndUnlockKeepsTheSamePage() async throws {
        let fixture = try makeFixture()
        await fixture.lockManager.unlock()
        XCTAssertFalse(fixture.lockManager.isLocked)
        fixture.host(RootView(initialReaderLaunch: ReaderLaunchRequest(book: fixture.book, initialPage: 2)))

        // 1. The reader, opened by RootView's own `fullScreenCover`, with its page container up.
        let opened = await fixture.wait("reader pages") {
            guard let presented = fixture.window.rootViewController?.presentedViewController else { return false }
            return presented.viewIfLoaded?.window != nil && pageContainer(in: presented)?.viewControllers?.isEmpty == false
        }
        guard opened else { return }
        let reader = try XCTUnwrap(fixture.window.rootViewController?.presentedViewController)
        let pages = try XCTUnwrap(pageContainer(in: reader))
        let coordinator = try XCTUnwrap(pages.dataSource as? PageCurlContainer.Coordinator)

        // Turn a page, so "the same page" differs from the launch request.
        let launchSlot = coordinator.displayedSlotIndex
        PageCurlController(coordinator: coordinator).step(by: 1)
        _ = await fixture.wait("page turn") {
            coordinator.displayedSlotIndex != launchSlot && !coordinator.isTransitioning
        }
        XCTAssertNotEqual(coordinator.displayedSlotIndex, launchSlot)
        let page = coordinator.displayedPage

        // 2. A sheet with a focused text field on top of the reader.
        let sheet = UIViewController()
        sheet.modalPresentationStyle = .pageSheet
        let field = UITextField(frame: CGRect(x: 20, y: 60, width: 200, height: 40))
        sheet.view.addSubview(field)
        reader.present(sheet, animated: false)
        _ = await fixture.wait("sheet") { field.window != nil && reader.presentedViewController === sheet }
        XCTAssertTrue(field.becomeFirstResponder(), "The sheet's field must take the keyboard")
        // Captured with the sheet up, so only locking and unlocking happen between the two snapshots.
        let visible = try await stableController(of: pages)
        XCTAssertEqual(coordinator.displayedPage, page)
        XCTAssertNil(fixture.coverWindow, "Nothing may cover the app while unlocked")

        // 3. Lock: the cover is above the reader and the sheet, and runs the real overlay's authentication.
        fixture.authenticator.succeeds = false
        let evaluationsBefore = fixture.authenticator.evaluations
        XCTAssertTrue(field.isFirstResponder, "Locking must have a keyboard to dismiss")
        fixture.lockManager.lockIfNeeded()
        _ = await fixture.wait("lock window") { fixture.coverWindow != nil }
        _ = await fixture.wait("overlay authentication") { fixture.authenticator.evaluations > evaluationsBefore }
        assertCovers(fixture)
        XCTAssertFalse(field.isFirstResponder, "The keyboard would otherwise stay above the lock screen")
        XCTAssertTrue(fixture.coverWindow?.isKeyWindow == true)
        XCTAssertTrue(reader.presentedViewController === sheet, "Locking must not dismiss anything")

        // 4. Unlock: same reader, same sheet, same page.
        fixture.authenticator.succeeds = true
        await fixture.lockManager.unlock()
        _ = await fixture.wait("cover removal") { fixture.coverWindow == nil }
        XCTAssertTrue(fixture.window.isKeyWindow)
        XCTAssertTrue(fixture.window.rootViewController?.presentedViewController === reader)
        XCTAssertTrue(reader.presentedViewController === sheet)
        XCTAssertTrue(pageContainer(in: reader) === pages)
        XCTAssertTrue(pages.viewControllers?.first === visible)
        XCTAssertEqual(coordinator.displayedPage, page)

        // 5. The app switcher: RootView's own `scenePhase` handling, with the reader and the sheet still up.
        fixture.scenePhase.phase = .inactive
        _ = await fixture.wait("privacy blur") { fixture.coverWindow != nil }
        assertCovers(fixture)
        XCTAssertFalse(fixture.lockManager.isLocked, "Inactive only blurs")
        XCTAssertTrue(fixture.window.isKeyWindow, "The blur takes no input")

        fixture.authenticator.succeeds = false
        fixture.scenePhase.phase = .background
        _ = await fixture.wait("background lock") { fixture.lockManager.isLocked && fixture.coverWindow?.isKeyWindow == true }
        assertCovers(fixture)

        fixture.authenticator.succeeds = true
        fixture.scenePhase.phase = .active
        _ = await fixture.wait("unlock on return") { !fixture.lockManager.isLocked && fixture.coverWindow == nil }
        XCTAssertTrue(fixture.window.rootViewController?.presentedViewController === reader)
        XCTAssertTrue(reader.presentedViewController === sheet)
        XCTAssertEqual(coordinator.displayedPage, page)
    }

    /// Waits for the page container to stop replacing its visible controller (late reloads after layout changes).
    private func stableController(of pages: UIPageViewController) async throws -> UIViewController {
        var last = pages.viewControllers?.first
        var quiet = 0
        for _ in 0 ..< 200 where quiet < 15 {
            try await Task.sleep(for: .milliseconds(30))
            let current = pages.viewControllers?.first
            quiet = current === last ? quiet + 1 : 0
            last = current
        }
        XCTAssertGreaterThanOrEqual(quiet, 15, "The visible page never settled")
        return try XCTUnwrap(last)
    }

    func testColdLaunchShowsInteractiveLockWindowUntilAuthenticated() async throws {
        let fixture = try makeFixture()
        fixture.authenticator.succeeds = false
        XCTAssertTrue(fixture.lockManager.isLocked)
        fixture.host(RootView())

        _ = await fixture.wait("lock window") { fixture.coverWindow != nil }
        _ = await fixture.wait("overlay authentication") { fixture.authenticator.evaluations > 0 }
        assertCovers(fixture)
        XCTAssertTrue(fixture.lockManager.isLocked)

        fixture.authenticator.succeeds = true
        await fixture.lockManager.unlock()
        _ = await fixture.wait("cover removal") { fixture.coverWindow == nil }
    }

    func testPrivacyBlurFollowsSceneActivityWithoutTakingInput() async throws {
        let fixture = try makeFixture()
        await fixture.lockManager.unlock()
        fixture.host(Color.clear)
        let presenter = AppLockWindowPresenter()
        fixture.attach(presenter)
        XCTAssertNil(fixture.coverWindow)

        presenter.isInactive = true
        presenter.refresh()
        let cover = try XCTUnwrap(fixture.coverWindow, "Must be covered before the app-switcher snapshot")
        assertCovers(fixture)
        XCTAssertFalse(cover.isKeyWindow)

        presenter.isInactive = false
        presenter.refresh()
        XCTAssertNil(fixture.coverWindow)
        XCTAssertTrue(cover.isHidden)
    }

    func testDetachedPresenterDropsTheCoverAndStopsFollowing() async throws {
        let fixture = try makeFixture()
        await fixture.lockManager.unlock()
        fixture.host(Color.clear)
        let presenter = AppLockWindowPresenter()
        fixture.attach(presenter)
        presenter.isInactive = true
        presenter.refresh()
        XCTAssertNotNil(fixture.coverWindow)

        presenter.detach()
        XCTAssertNil(fixture.coverWindow)
        fixture.lockManager.lockIfNeeded()
        XCTAssertTrue(fixture.lockManager.isLocked)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(fixture.coverWindow, "The observation ended with the detach")
        presenter.refresh()
        XCTAssertNil(fixture.coverWindow)
    }

    func testCoverageRules() {
        func resolve(inactive: Bool, enabled: Bool, locked: Bool, authenticating: Bool) -> AppLockCoverage {
            AppLockCoverage.resolve(
                isInactive: inactive, isLockEnabled: enabled, isLocked: locked, isAuthenticating: authenticating,
            )
        }
        XCTAssertEqual(resolve(inactive: false, enabled: true, locked: true, authenticating: true), .locked)
        XCTAssertEqual(resolve(inactive: true, enabled: true, locked: false, authenticating: false), .privacy)
        XCTAssertEqual(resolve(inactive: true, enabled: true, locked: false, authenticating: true), .none)
        XCTAssertEqual(resolve(inactive: true, enabled: false, locked: false, authenticating: false), .none)
        XCTAssertEqual(resolve(inactive: false, enabled: true, locked: false, authenticating: false), .none)
    }

    /// The unit-test host must not run the live app (network, Keychain, persisted library).
    func testUnitTestHostDoesNotMountTheLiveRootView() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        XCTAssertFalse(scene.windows.isEmpty, "The host still provides a window scene")
        for window in scene.windows {
            XCTAssertTrue(window.allSubviews(of: UITabBar.self).isEmpty, "RootView's tab bar is mounted")
        }
    }
}

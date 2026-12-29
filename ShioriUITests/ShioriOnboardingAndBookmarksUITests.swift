import XCTest

/// Putting off the first-launch setup, and returning to a book from the bookmarks and the reading history.
final class ShioriOnboardingAndBookmarksUITests: XCTestCase {
    @MainActor
    func testOnboardingSkipPersistsAcrossColdRelaunch() {
        var app = launchApp(arguments: ["--uitesting", "--uitesting-reset", "--uitesting-persistent-store"])

        let onboarding = app.element("onboarding.trySamples").require(timeout: UITestTimeout.long)
        loginDismissButton(in: app).require().tap()
        onboarding.requireGone()
        app.element("emptyLibrary.trySamples").require()
        app.terminate()

        app = launchApp(arguments: ["--uitesting", "--uitesting-persistent-store"])
        let trySamples = app.element("emptyLibrary.trySamples").require(timeout: UITestTimeout.long)
        assertNoOnboarding(in: app)

        // Onboarding would cover the empty shelf: using it proves that none came up later either.
        trySamples.tap()
        app.element(SampleLibrary.series).require(timeout: UITestTimeout.long)
        assertNoOnboarding(in: app)
    }

    @MainActor
    func testBookmarkAndHistoryRowsReopenReaderViaBookOpener() {
        let total = SampleLibrary.firstVolumePageCount
        let app = launchApp(arguments: ["--uitesting", "--uitesting-reset", "--uitesting-seed-samples"])

        let canvas = app.openFirstSampleVolume()
        // The samples read right to left: the left edge turns to the next page.
        app.tap(atNormalizedX: 0.15, y: 0.5)
        app.quietReaderFooter(totalPages: total).requireLabel(otherThan: "1 / \(total)")

        app.tap(atNormalizedX: 0.5, y: 0.5)
        app.element("reader.hud.bookmark").require().tap()
        let save = app.button(identifiers: ["bookmarkEditor.save"], labels: ["保存", "Save"])
        save.require().tap()
        save.requireGone()
        app.element("reader.hud.back").require().tap()
        canvas.requireGone()

        app.tapTab(identifier: "tab.bookmarks", jaLabel: "しおり・履歴", enLabel: "Bookmarks")
        // Rows are named after the page index, so this is the second page.
        app.element("bookmarks.row.\(SampleLibrary.firstVolumeId).1").require().tap()
        app.requireOpenReader(totalPages: total)
        app.closeReader(expectingPageLabel: "2 / \(total)")

        app.element("bookmarksHistory.segment").require()
        app.button(labels: ["読書履歴", "History"]).require().tap()
        app.element("history.row.\(SampleLibrary.firstVolumeId)").require().tap()
        app.requireOpenReader(totalPages: total)
        app.closeReader(expectingPageLabel: "2 / \(total)")
    }

    /// "Later" on the first-launch login. Toolbar buttons do not always keep their identifier.
    @MainActor
    private func loginDismissButton(in app: XCUIApplication) -> XCUIElement {
        app.button(identifiers: ["jellyfin.login.dismiss"], labels: ["あとで", "Later"])
    }

    @MainActor
    private func assertNoOnboarding(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.element("onboarding.trySamples").exists, "Onboarding came back", file: file, line: line)
        XCTAssertFalse(loginDismissButton(in: app).exists, "The login came back", file: file, line: line)
    }
}

import XCTest

/// The daily journey: pick a book, read on, and find the place again after the app was closed.
final class ShioriCoreJourneyUITests: XCTestCase {
    @MainActor
    func testColdLaunchSamplesPageTurnAndRelaunchRestoresProgress() {
        let total = SampleLibrary.firstVolumePageCount
        var app = launchApp(arguments: ["--uitesting", "--uitesting-reset", "--uitesting-persistent-store"])

        let trySamples = app.element("onboarding.trySamples").require(timeout: UITestTimeout.long)
        trySamples.tap()
        trySamples.requireGone(timeout: UITestTimeout.long)
        app.element(SampleLibrary.series).require(timeout: UITestTimeout.long)

        // The samples are saved in one transaction, and opening a book saves nothing: the next commit is the page turn.
        // The count is read here because the reader covers it.
        app.waitForPersistenceCommit(after: "0", timeout: UITestTimeout.long)
        let commitBeforeReading = app.persistenceCommitToken()

        app.openFirstSampleVolume()
        let footer = app.quietReaderFooter(totalPages: total)
        XCTAssertEqual(footer.label, "1 / \(total)")

        // The samples read right to left: the left edge turns to the next page.
        app.tap(atNormalizedX: 0.15, y: 0.5)
        footer.requireLabel(otherThan: "1 / \(total)")
        app.closeReader(expectingPageLabel: "2 / \(total)")

        // `terminate()` kills the app, so the page has to be on disk before.
        app.waitForPersistenceCommit(after: commitBeforeReading, timeout: UITestTimeout.long)
        app.terminate()

        app = launchApp(arguments: ["--uitesting", "--uitesting-persistent-store"])
        app.element(SampleLibrary.series).require(timeout: UITestTimeout.long)
        app.element(SampleLibrary.firstVolumeContinue).require()
        XCTAssertFalse(app.element("onboarding.trySamples").exists, "Onboarding came back")

        app.openFirstSampleVolume()
        XCTAssertEqual(app.quietReaderFooter(totalPages: total).label, "2 / \(total)")
        app.closeReader(expectingPageLabel: "2 / \(total)")
    }
}

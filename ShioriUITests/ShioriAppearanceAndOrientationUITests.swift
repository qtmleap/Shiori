import XCTest

/// Rotating the device must not lose the reader's place, and the reader has to work in dark mode.
final class ShioriAppearanceAndOrientationUITests: XCTestCase {
    @MainActor
    func testReaderRotationPreservesCurrentPageAcrossSpreadTransition() {
        // Registered first, so that a failure halfway through does not leave the device sideways.
        addTeardownBlock { @MainActor in
            XCUIDevice.shared.orientation = .portrait
        }
        let app = launchApp(arguments: ["--uitesting", "--uitesting-reset", "--uitesting-seed-samples"])
        let canvas = app.openFirstSampleVolume()

        let total = SampleLibrary.firstVolumePageCount
        let hud = app.element("reader.hud")
        let pageLabel = app.element("reader.hud.pageLabel")

        // Page 2 leads the spread of pages 2 and 3, so it is the same place in both orientations.
        app.tap(atNormalizedX: 0.15, y: 0.5)
        requireQuietFooter("2 / \(total)", in: app)

        XCUIDevice.shared.orientation = .landscapeLeft
        // iPad and unlocked iPhones rotate into two-page spread ("2-3 / 10"); if the host simulator
        // keeps the window in portrait, page 2 must still remain preserved without jumping.
        let spreadLabel = "2-3 / \(total)"
        let spreadAppeared = app.staticTexts
            .matching(NSPredicate(format: "label == %@", spreadLabel))
            .firstMatch
            .waitForExistence(timeout: UITestTimeout.standard)
        let windowFrame = app.windows.firstMatch.frame
        let isLandscape = windowFrame.width > windowFrame.height
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(isLandscape, "iPad simulator should rotate to landscape")
        }
        let expectedRotatedLabel = isLandscape ? spreadLabel : "2 / \(total)"
        if !spreadAppeared {
            requireQuietFooter(expectedRotatedLabel, in: app)
        }

        if !hud.exists {
            app.tap(atNormalizedX: 0.5, y: 0.5)
        }
        XCTAssertEqual(pageLabel.require().label, expectedRotatedLabel)
        app.tap(atNormalizedX: 0.5, y: 0.5)
        hud.requireGone()

        XCUIDevice.shared.orientation = .portrait
        requireQuietFooter("2 / \(total)", in: app)

        if !hud.exists {
            app.tap(atNormalizedX: 0.5, y: 0.5)
        }
        XCTAssertEqual(pageLabel.require().label, "2 / \(total)")
        app.element("reader.hud.back").require().tap()
        canvas.requireGone()
    }

    @MainActor
    func testDarkModeBookshelfAndReaderJourney() {
        let app = launchApp(arguments: [
            "--uitesting", "--uitesting-reset", "--uitesting-seed-samples", "--uitesting-dark-mode",
        ])
        app.element(SampleLibrary.series).require(timeout: UITestTimeout.long)

        app.tapTab(identifier: "tab.settings", jaLabel: "設定", enLabel: "Settings")
        app.button(identifiers: ["settings.jellyfin.connect"], labels: ["サーバーに接続", "Connect to Server"]).require()
        app.tapTab(identifier: "tab.bookshelf", jaLabel: "本棚", enLabel: "Bookshelf")

        let canvas = app.openFirstSampleVolume()
        let total = SampleLibrary.firstVolumePageCount
        let footer = app.quietReaderFooter(totalPages: total)
        let firstPage = footer.require().label
        app.tap(atNormalizedX: 0.15, y: 0.5)
        footer.requireLabel(otherThan: firstPage)

        app.tap(atNormalizedX: 0.5, y: 0.5)
        app.element("reader.hud.settings").require().tap()

        app.button(labels: ["完了", "Done"]).require()
        let darkBackground = app.switches["readerSettings.darkBackground"]
        app.scrollUp(to: darkBackground)
        XCTAssertEqual(darkBackground.value as? String, "1")
        let closeSettings = app.button(labels: ["完了", "Done"]).require()
        closeSettings.tap()
        closeSettings.requireGone()

        XCTAssertEqual(app.element("reader.hud.pageLabel").require().label, "2 / \(total)")
        app.element("reader.hud.back").require().tap()
        canvas.requireGone()
        app.element(SampleLibrary.firstVolume).require()
    }

    /// Waits for the quiet footer to read exactly `label`; a rotation may redraw it more than once.
    @MainActor
    private func requireQuietFooter(
        _ label: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch.require(file: file, line: line)
    }
}

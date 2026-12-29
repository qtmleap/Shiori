import XCTest

/// Upper bounds for `waitForExistence` and friends; a passing run moves on as soon as the element is there.
enum UITestTimeout {
    static let standard: TimeInterval = 10
    /// Launching, and drawing and archiving the sample books.
    static let long: TimeInterval = 60
}

/// The bundled sample books, as the UI tests see them.
enum SampleLibrary {
    static let series = "bookshelf.series.栞の旅路"
    static let firstVolumeId = "sample-sample_shiori_vol1.epub"
    static let firstVolume = "bookshelf.book.sample-sample_shiori_vol1.epub"
    static let firstVolumeContinue = "bookshelf.continue.sample-sample_shiori_vol1.epub"
    static let firstVolumePageCount = 10
    static let novelBook = "bookshelf.book.sample-sample_shiori_novel.epub"
    static let novelDetailButton = "bookshelf.book.sample-sample_shiori_novel.epub.detail"
    /// Downloaded from the mock Jellyfin account; only there with `--uitesting-mock-session --uitesting-seed-samples`.
    static let remoteDownloadedBook = "bookshelf.book.jf-uitest-remote-1"
    static let remoteDownloadedBookPageCount = 8
}

@MainActor
extension XCTestCase {
    /// Launches the app in the isolated UI testing state (see `UITestingLaunchConfig`), in portrait.
    func launchApp(arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }
}

@MainActor
extension XCUIApplication {
    /// The first element with this accessibility identifier, whatever its type.
    func element(_ identifier: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// The first button known by one of these identifiers, or else by one of these labels.
    func button(identifiers: [String] = [], labels: [String] = []) -> XCUIElement {
        buttons.matching(NSPredicate(format: "identifier IN %@ OR label IN %@", identifiers, labels)).firstMatch
    }

    /// Selects a tab. Tab bar items do not always carry their identifier, and iPad shows the bar at the top, so the
    /// localized labels are accepted as well.
    func tapTab(
        identifier: String,
        jaLabel: String,
        enLabel: String,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        let predicate = NSPredicate(format: "identifier == %@ OR label IN %@", identifier, [jaLabel, enLabel])
        if UIDevice.current.userInterfaceIdiom != .pad {
            let tabBarButton = tabBars.buttons.matching(predicate).firstMatch
            if tabBarButton.waitForExistence(timeout: UITestTimeout.standard) {
                tabBarButton.tap()
                return
            }
        }
        let matchingButtons = buttons.matching(predicate)
        _ = matchingButtons.firstMatch.waitForExistence(timeout: UITestTimeout.standard)
        if let hittable = matchingButtons.allElementsBoundByIndex.first(where: \.isHittable) {
            hittable.tap()
        } else {
            matchingButtons.firstMatch.require(file: file, line: line).tap()
        }
    }

    /// Taps a point given as a fraction of the window, e.g. one of the reader's tap zones.
    func tap(atNormalizedX x: CGFloat, y: CGFloat) {
        coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }

    /// Swipes up until the element can be tapped. Lazy lists only create rows that come near the screen.
    func scrollUp(to element: XCUIElement, maxSwipes: Int = 8, file: StaticString = #filePath, line: UInt = #line) {
        _ = element.waitForExistence(timeout: 1)
        var swipes = 0
        while !(element.exists && element.isHittable), swipes < maxSwipes {
            swipeUp()
            swipes += 1
        }
        XCTAssertTrue(element.exists && element.isHittable, "Cannot scroll to \(element)", file: file, line: line)
    }

    /// Closes a confirmation dialog without choosing anything. Shown as a popover (iPad) it has no cancel button; a tap
    /// outside closes it.
    func dismissConfirmationDialog() {
        let cancel = button(labels: ["キャンセル", "Cancel"])
        if cancel.exists {
            cancel.tap()
            return
        }
        let dismissRegion = element("PopoverDismissRegion")
        if dismissRegion.exists {
            dismissRegion.tap()
        } else {
            tap(atNormalizedX: 0.5, y: 0.08)
        }
    }
}

// MARK: - Reader

@MainActor
extension XCUIApplication {
    /// Opens the first sample volume from the bookshelf and returns the reader's canvas once a page is on screen.
    @discardableResult
    func openFirstSampleVolume(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let series = element(SampleLibrary.series).require(timeout: UITestTimeout.long, file: file, line: line)
        scrollUp(to: series, file: file, line: line)
        series.tap()
        let volume = element(SampleLibrary.firstVolume).require(file: file, line: line)
        scrollUp(to: volume, file: file, line: line)
        volume.tap()
        return requireOpenReader(totalPages: SampleLibrary.firstVolumePageCount, file: file, line: line)
    }

    /// Waits until the reader shows a page, with its HUD hidden as after every opening. Returns its canvas.
    @discardableResult
    func requireOpenReader(totalPages: Int, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let canvas = element("reader.canvas").require(timeout: UITestTimeout.long, file: file, line: line)
        quietReaderFooter(totalPages: totalPages).require(timeout: UITestTimeout.long, file: file, line: line)
        return canvas
    }

    /// The page label the reader shows while its HUD is hidden.
    func quietReaderFooter(totalPages: Int) -> XCUIElement {
        staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " / \(totalPages)")).firstMatch
    }

    /// Shows the hidden HUD, checks its page label, and closes the reader with its back button.
    func closeReader(expectingPageLabel label: String, file: StaticString = #filePath, line: UInt = #line) {
        tap(atNormalizedX: 0.5, y: 0.5)
        let pageLabel = element("reader.hud.pageLabel").require(file: file, line: line)
        XCTAssertEqual(pageLabel.label, label, file: file, line: line)
        element("reader.hud.back").require(file: file, line: line).tap()
        element("reader.canvas").requireGone(file: file, line: line)
    }
}

// MARK: - Persistence

@MainActor
extension XCUIApplication {
    /// Counts the database transactions committed since launch (see `UITestingPersistenceBadge`).
    private var persistenceCommitBadge: XCUIElement {
        element("uitesting.persistence.commits")
    }

    /// The current commit count, to pass to `waitForPersistenceCommit(after:)`; "0" right after launch.
    ///
    /// The badge belongs to the root screen: neither this nor the wait works while onboarding, the reader or another
    /// full-screen cover hides it. The count itself goes on meanwhile.
    func persistenceCommitToken(file: StaticString = #filePath, line: UInt = #line) -> String {
        persistenceCommitBadge.require(file: file, line: line).value as? String ?? "0"
    }

    /// Fails the test unless a transaction is committed after `previousToken` was read. What it wrote is on disk then,
    /// and survives `terminate()`.
    func waitForPersistenceCommit(
        after previousToken: String,
        timeout: TimeInterval = UITestTimeout.standard,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        let committed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND value != %@", previousToken),
            object: persistenceCommitBadge,
        )
        let result = XCTWaiter.wait(for: [committed], timeout: timeout)
        XCTAssertEqual(result, .completed, "Nothing was committed after \(previousToken)", file: file, line: line)
    }
}

@MainActor
extension XCUIElement {
    /// Fails the test unless the element shows up in time.
    @discardableResult
    func require(
        timeout: TimeInterval = UITestTimeout.standard,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) -> XCUIElement {
        XCTAssertTrue(waitForExistence(timeout: timeout), "Missing element: \(self)", file: file, line: line)
        return self
    }

    /// Fails the test unless the element goes away in time.
    func requireGone(
        timeout: TimeInterval = UITestTimeout.standard,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        XCTAssertTrue(waitForNonExistence(timeout: timeout), "Still there: \(self)", file: file, line: line)
    }

    /// Fails the test unless the label changes from `oldLabel` in time.
    func requireLabel(
        otherThan oldLabel: String,
        timeout: TimeInterval = UITestTimeout.standard,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", oldLabel), object: self)
        let result = XCTWaiter.wait(for: [changed], timeout: timeout)
        XCTAssertEqual(result, .completed, "Label stayed \(oldLabel)", file: file, line: line)
    }

    /// Fails the test unless the element can be used in time.
    func requireEnabled(
        timeout: TimeInterval = UITestTimeout.standard,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"),
            object: self,
        )
        let result = XCTWaiter.wait(for: [enabled], timeout: timeout)
        XCTAssertEqual(result, .completed, "Still disabled: \(self)", file: file, line: line)
    }
}

import XCTest

/// The journeys every build has to get through: first launch, reading, and the warning before data is erased.
final class ShioriBaselineUITests: XCTestCase {
    private enum SampleLibrary {
        static let series = "bookshelf.series.栞の旅路"
        static let firstVolume = "bookshelf.book.sample-sample_shiori_vol1.epub"
        static let firstVolumePageCount = 10
    }

    @MainActor
    func testFirstLaunchOnboardingAddsSamplesAndShowsBookshelf() {
        let app = launchApp(arguments: ["--uitesting", "--uitesting-reset"])

        let trySamples = app.element("onboarding.trySamples").require(timeout: UITestTimeout.long)
        trySamples.tap()

        trySamples.requireGone(timeout: UITestTimeout.long)
        app.element(SampleLibrary.series).require(timeout: UITestTimeout.long)
    }

    @MainActor
    func testOpenSampleBookAndNavigatePagesInReader() {
        let app = launchApp(arguments: ["--uitesting", "--uitesting-reset", "--uitesting-seed-samples"])

        app.element(SampleLibrary.series).require(timeout: UITestTimeout.long).tap()
        let volume = app.element(SampleLibrary.firstVolume).require()
        app.scrollUp(to: volume)
        volume.tap()

        let canvas = app.element("reader.canvas").require(timeout: UITestTimeout.long)
        // With the HUD hidden, the quiet footer is what tells which page is on screen.
        let total = SampleLibrary.firstVolumePageCount
        let footer = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " / \(total)")).firstMatch
        footer.require(timeout: UITestTimeout.long)

        let hud = app.element("reader.hud")
        let pageLabel = app.element("reader.hud.pageLabel")
        app.tap(atNormalizedX: 0.5, y: 0.5)
        XCTAssertEqual(pageLabel.require().label, "1 / \(total)")

        // Each tap waits for its effect, so that two of them are never taken for a double tap.
        app.tap(atNormalizedX: 0.5, y: 0.5)
        hud.requireGone()
        let firstPage = footer.require().label

        // The samples read right to left: the left edge turns to the next page.
        app.tap(atNormalizedX: 0.15, y: 0.5)
        footer.requireLabel(otherThan: firstPage)

        app.tap(atNormalizedX: 0.5, y: 0.5)
        XCTAssertEqual(pageLabel.require().label, "2 / \(total)")

        app.element("reader.hud.back").require().tap()
        canvas.requireGone()
        app.element(SampleLibrary.firstVolume).require()
    }

    @MainActor
    func testSettingsDestructiveSignOutConfirmationShowsDataLossWarning() {
        let app = launchApp(arguments: [
            "--uitesting", "--uitesting-reset", "--uitesting-skip-onboarding", "--uitesting-mock-session",
        ])
        app.tapTab(identifier: "tab.settings", jaLabel: "設定", enLabel: "Settings")

        let signOut = app.button(identifiers: ["settings.signOut", "settings.signOut.button"])
        app.scrollUp(to: signOut)
        let warning = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "しおり・メモ", "bookmarks, notes"))
            .firstMatch
        XCTAssertFalse(warning.exists, "The warning belongs to the confirmation dialog")
        signOut.tap()

        // Dialog actions do not always keep their identifiers.
        let deleteRemote = app.button(
            identifiers: ["settings.signOut.deleteRemote"],
            labels: ["ログアウトしてリモート蔵書を削除", "Sign Out and Delete Remote Books"],
        )
        let keepDownloads = app.button(
            identifiers: ["settings.signOut.keepDownloads"],
            labels: ["ログアウト（ダウンロード済みを残す）", "Sign Out (Keep Downloads)"],
        )
        deleteRemote.require()
        keepDownloads.require()
        warning.require()

        dismissDialog(in: app)
        deleteRemote.requireGone()
        // Still signed in: nothing was erased.
        signOut.require()
    }

    /// A confirmation dialog shown as a popover has no cancel button; a tap outside closes it.
    @MainActor
    private func dismissDialog(in app: XCUIApplication) {
        let cancel = app.button(labels: ["キャンセル", "Cancel"])
        if cancel.exists {
            cancel.tap()
            return
        }
        let dismissRegion = app.element("PopoverDismissRegion")
        if dismissRegion.exists {
            dismissRegion.tap()
        } else {
            app.tap(atNormalizedX: 0.5, y: 0.08)
        }
    }
}

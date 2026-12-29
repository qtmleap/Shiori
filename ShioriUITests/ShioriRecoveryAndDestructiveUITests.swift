import XCTest

/// Destructive actions have to ask first and do nothing when cancelled, and a damaged database has to be recoverable.
final class ShioriRecoveryAndDestructiveUITests: XCTestCase {
    @MainActor
    func testLocalBookDeleteCancelPreservesAndConfirmRemoves() {
        let app = launchApp(arguments: ["--uitesting", "--uitesting-reset", "--uitesting-seed-samples"])
        app.element(SampleLibrary.series).require(timeout: UITestTimeout.long)

        // The list layout opens the details with a tap on both iPhone and iPad.
        app.element("bookshelf.filter").require().tap()
        app.button(labels: ["リスト", "List"]).require().tap()

        let detail = app.element(SampleLibrary.novelDetailButton)
        let done = app.button(identifiers: ["bookDetail.done"], labels: ["完了", "Done"])
        let remove = app.button(identifiers: ["bookDetail.removeFromLibrary"])
        // The dialog action reads like the row that opens it, so the row has to be left out of the label match.
        let confirm = app.buttons
            .matching(NSPredicate(
                format: "identifier == %@ OR (label IN %@ AND identifier != %@)",
                "bookDetail.removeFromLibrary.confirm",
                ["本棚から削除", "Remove from Shelf"],
                "bookDetail.removeFromLibrary",
            ))
            .firstMatch

        app.scrollUp(to: detail)
        detail.tap()
        done.require()
        app.scrollUp(to: remove)
        remove.tap()
        confirm.require()

        app.dismissConfirmationDialog()
        confirm.requireGone()
        remove.require()
        done.tap()
        done.requireGone()
        app.element(SampleLibrary.novelBook).require()

        app.scrollUp(to: detail)
        detail.tap()
        done.require()
        app.scrollUp(to: remove)
        remove.tap()
        confirm.require().tap()

        done.requireGone()
        app.element(SampleLibrary.novelBook).requireGone()
    }

    @MainActor
    func testSignOutKeepDownloadsSignsOutCleanly() {
        let app = launchSignedInWithDownloadedRemoteBook()
        app.tapTab(identifier: "tab.settings", jaLabel: "設定", enLabel: "Settings")

        let signOut = app.button(identifiers: ["settings.signOut.button"])
        let keepDownloads = app.button(
            identifiers: ["settings.signOut.keepDownloads"],
            labels: ["ログアウト（ダウンロード済みを残す）", "Sign Out (Keep Downloads)"],
        )

        app.scrollUp(to: signOut)
        signOut.tap()
        keepDownloads.require()

        app.dismissConfirmationDialog()
        keepDownloads.requireGone()
        // Still signed in.
        signOut.require()

        signOut.tap()
        if !keepDownloads.waitForExistence(timeout: 3) {
            signOut.tap()
        }
        keepDownloads.require().tap()

        signOut.requireGone()
        requireConnectButton(in: app)

        // Without a session nothing can be downloaded again, so the reader proves that the file was kept.
        app.tapTab(identifier: "tab.bookshelf", jaLabel: "本棚", enLabel: "Bookshelf")
        app.element(SampleLibrary.series).require()
        let remoteBook = app.element(SampleLibrary.remoteDownloadedBook).require()
        app.scrollUp(to: remoteBook)
        remoteBook.tap()
        let total = SampleLibrary.remoteDownloadedBookPageCount
        app.requireOpenReader(totalPages: total)
        app.closeReader(expectingPageLabel: "1 / \(total)")

        remoteBook.require()
        app.element(SampleLibrary.series).require()
    }

    @MainActor
    func testSignOutDeleteRemoteSignsOutAndPreservesLocalSamples() {
        let app = launchSignedInWithDownloadedRemoteBook()
        app.tapTab(identifier: "tab.settings", jaLabel: "設定", enLabel: "Settings")

        let signOut = app.button(identifiers: ["settings.signOut.button"])
        app.scrollUp(to: signOut)
        signOut.tap()
        app.button(
            identifiers: ["settings.signOut.deleteRemote"],
            labels: ["ログアウトしてリモート蔵書を削除", "Sign Out and Delete Remote Books"],
        ).require().tap()

        signOut.requireGone()
        requireConnectButton(in: app)

        // Wiping the remote account leaves books that live only on this device alone. The series comes first: once it
        // shows, a missing remote book is really gone and not just not drawn yet.
        app.tapTab(identifier: "tab.bookshelf", jaLabel: "本棚", enLabel: "Bookshelf")
        app.element(SampleLibrary.series).require()
        app.element(SampleLibrary.remoteDownloadedBook).requireGone()
        app.element(SampleLibrary.series).require()
    }

    @MainActor
    func testCorruptedStoreRecoveryRetryStaysAndResetEntersBookshelf() {
        let app = launchApp(arguments: [
            "--uitesting", "--uitesting-reset", "--uitesting-skip-onboarding", "--uitesting-corrupted-store",
        ])

        let retry = app.button(identifiers: ["persistenceRecovery.retry"])
        let reset = app.button(identifiers: ["persistenceRecovery.reset"])
        let confirm = app.button(
            identifiers: ["persistenceRecovery.reset.confirm"],
            labels: ["バックアップして初期化", "Back Up and Reset"],
        )
        retry.require(timeout: UITestTimeout.long)
        reset.require()

        // Both buttons are disabled while the database is being read again.
        retry.tap()
        retry.requireEnabled()
        XCTAssertTrue(retry.exists, "Retrying a damaged database has to stay on the recovery screen")
        XCTAssertTrue(reset.exists, "A damaged database has to stay resettable")

        reset.tap()
        confirm.require()
        app.dismissConfirmationDialog()
        confirm.requireGone()
        reset.require()

        reset.tap()
        confirm.require().tap()

        reset.requireGone(timeout: UITestTimeout.long)
        app.element("emptyLibrary.trySamples").require(timeout: UITestTimeout.long)
    }

    /// Signed into the mock account, with the samples and one downloaded book of that account on the bookshelf.
    @MainActor
    private func launchSignedInWithDownloadedRemoteBook(
        file: StaticString = #filePath,
        line: UInt = #line,
    ) -> XCUIApplication {
        let app = launchApp(arguments: [
            "--uitesting", "--uitesting-reset", "--uitesting-skip-onboarding", "--uitesting-mock-session",
            "--uitesting-seed-samples",
        ])
        app.element(SampleLibrary.series).require(timeout: UITestTimeout.long, file: file, line: line)
        app.element(SampleLibrary.remoteDownloadedBook).require(file: file, line: line)
        return app
    }

    /// The Jellyfin section is above the sign-out row, and a lazy list may have let go of it.
    @MainActor
    private func requireConnectButton(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        let connect = app.button(identifiers: ["settings.jellyfin.connect"], labels: ["サーバーに接続", "Connect to Server"])
        var swipes = 0
        while !connect.waitForExistence(timeout: 1), swipes < 8 {
            app.swipeDown()
            swipes += 1
        }
        connect.require(file: file, line: line)
    }
}

@testable import Shiori
import ShioriCore
import UIKit
import XCTest

extension ShioriTests {
    func testPageTurnPolicyMatchesReaderChromeRules() {
        for mode in ReaderInteractionMode.allCases {
            XCTAssertEqual(
                ReaderPageTurnPolicy.resolve(showingSettingsSheet: true, showHUD: false, interactionMode: mode),
                .ignore,
                "Settings sheet swallows page taps in \(mode)",
            )
            XCTAssertEqual(
                ReaderPageTurnPolicy.resolve(showingSettingsSheet: false, showHUD: false, interactionMode: mode),
                .turn,
            )
        }
        XCTAssertEqual(
            ReaderPageTurnPolicy.resolve(showingSettingsSheet: false, showHUD: true, interactionMode: .kindle),
            .dismissHUD,
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.resolve(showingSettingsSheet: false, showHUD: true, interactionMode: .iBunkoS),
            .turn,
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.resolve(showingSettingsSheet: false, showHUD: true, interactionMode: .books),
            .turn,
        )
    }

    @MainActor
    func testTextPagingIsConsumedUntilChapterIsReady() {
        let view = TextChapterView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        XCTAssertEqual(view.page(forward: true), .notReady)
        XCTAssertEqual(view.page(forward: false), .notReady)
        view.render(TextChapterView.Content(
            title: nil,
            body: "本文",
            style: .init(),
            palette: TextChapterPalette(darkBackground: false, warmth: 0),
        ))
        XCTAssertEqual(view.page(forward: true), .notReady, "Still loading: tap must not skip the chapter")
    }
}

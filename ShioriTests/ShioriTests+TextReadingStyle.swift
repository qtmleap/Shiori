import ShioriCore
import XCTest

extension ShioriTests {
    func testTextReadingStyleDefaults() {
        let style = TextReadingStyle()
        XCTAssertTrue(style.vertical)
        XCTAssertEqual(style.font, .mincho)
        XCTAssertEqual(style.size, 18)
        XCTAssertEqual(ReaderSettings().textStyle, style)
    }

    func testTextReadingStyleSizeIsClamped() {
        XCTAssertEqual(TextReadingStyle(size: 4).size, 12)
        XCTAssertEqual(TextReadingStyle(size: 99).size, 36)

        var style = TextReadingStyle(size: 36)
        style.size += 1
        XCTAssertEqual(style.size, 36)
        XCTAssertFalse(style.canIncreaseSize)
        style.size = 0
        XCTAssertEqual(style.size, 12)
        XCTAssertFalse(style.canDecreaseSize)
        style.size += 1
        XCTAssertEqual(style.size, 13)
    }

    func testTextReadingStyleCodableRoundTripAndLenientDecoding() throws {
        let style = TextReadingStyle(vertical: false, font: .rounded, size: 24)
        let data = try JSONEncoder().encode(style)
        XCTAssertEqual(try JSONDecoder().decode(TextReadingStyle.self, from: data), style)

        // Missing keys, unknown font and out-of-range size all degrade gracefully.
        let partial = try JSONDecoder().decode(TextReadingStyle.self, from: Data("{\"vertical\":false}".utf8))
        XCTAssertEqual(partial, TextReadingStyle(vertical: false))
        let odd = try JSONDecoder().decode(
            TextReadingStyle.self,
            from: Data("{\"font\":\"comic\",\"size\":500}".utf8),
        )
        XCTAssertEqual(odd.font, .mincho)
        XCTAssertEqual(odd.size, 36)
    }

    func testReaderSettingsTextStyleBackwardCompatibleAndPersisted() throws {
        let legacy = try JSONDecoder().decode(ReaderSettings.self, from: Data("{\"readingDirection\":\"ltr\"}".utf8))
        XCTAssertEqual(legacy.textStyle, TextReadingStyle())

        var settings = ReaderSettings()
        settings.textStyle = TextReadingStyle(vertical: false, font: .gothic, size: 30)
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(ReaderSettings.self, from: data).textStyle, settings.textStyle)

        // A corrupt `textStyle` must not discard the rest of the user's settings.
        let corrupt = try JSONDecoder().decode(
            ReaderSettings.self,
            from: Data("{\"readingDirection\":\"ltr\",\"textStyle\":\"oops\"}".utf8),
        )
        XCTAssertEqual(corrupt.readingDirection, .ltr)
        XCTAssertEqual(corrupt.textStyle, TextReadingStyle())
    }
}

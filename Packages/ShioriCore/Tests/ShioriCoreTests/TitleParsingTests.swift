@testable import ShioriCore
import XCTest

final class TitleParsingTests: XCTestCase {
    private struct Example {
        let title: String
        let series: String
        let volume: Double?

        init(_ title: String, _ series: String, _ volume: Double?) {
            (self.title, self.series, self.volume) = (title, series, volume)
        }
    }

    private func check(_ examples: [Example], file: StaticString = #filePath, line: UInt = #line) {
        for example in examples {
            let series = MangaItem.inferSeriesName(from: example.title)
            XCTAssertEqual(series, example.series, example.title, file: file, line: line)
            let volume = MangaItem.inferVolumeNumber(from: example.title)
            XCTAssertEqual(volume, example.volume, example.title, file: file, line: line)
            // The shelf derives its label from the stored series name again.
            XCTAssertEqual(MangaItem.inferSeriesName(from: series), series, "\(example.title): again", file: file, line: line)
        }
    }

    func testEnglishReleaseNames() {
        check([
            Example("Chainsaw Man 012 (2021)", "Chainsaw Man", 12),
            Example("Berserk v01 (2003) (Digital)", "Berserk", 1),
            Example("Berserk v01 (2003) (Digital) (danke-Empire)", "Berserk", 1),
            Example("Berserk (2003) v01", "Berserk", 1),
            Example("Monster v02 (2014-2016) (digital-HD)", "Monster", 2),
            Example("Akira v3 (Web)", "Akira", 3),
            Example("Akira v3 [Scan]", "Akira", 3),
            Example("Akira v3 (Scans) (1988)", "Akira", 3),
            Example("Blame (2016) (4)", "Blame", 4),
            Example("Nana #7 (Viz Comics)", "Nana", 7),
        ])
    }

    func testVolumeWords() {
        check([
            Example("Vagabond - Volume 3", "Vagabond", 3),
            Example("Vagabond – Volume 03", "Vagabond", 3),
            Example("Vagabond Volume 3", "Vagabond", 3),
            Example("vagabond volume 3", "vagabond", 3),
            Example("One Piece, Vol. 12", "One Piece", 12),
            Example("One Piece, Volume 12 (2004)", "One Piece", 12),
            Example("One Piece Vol.12", "One Piece", 12),
            Example("One Piece Vol 12.5", "One Piece", 12.5),
            Example("Dune: Vol. 3", "Dune", 3),
            Example("Dune - 3", "Dune", 3),
        ])
    }

    func testJapaneseTitles() {
        check([
            Example("作品【単話】（１） (FEEL COMICS)", "作品", 1),
            Example("作品（２）（ＦＥＥＬ　ＣＯＭＩＣＳ）", "作品", 2),
            Example("作品 第3巻 (2021)", "作品", 3),
            Example("作品 第3.5巻", "作品", 3.5),
            Example("作品　４巻【電子限定特典付き】 (ヤングジャンプコミックス)", "作品", 4),
            Example("１Ｆの騎士　１巻 (ＦＵＺコミックス)", "１Ｆの騎士", 1),
            Example("中学性日記 ： 4", "中学性日記", 4),
            Example("20世紀少年 22", "20世紀少年", 22),
            Example("Fate -Zero- 3巻", "Fate -Zero-", 3),
            Example("작품 5 (2020) (Digital)", "작품", 5),
        ])
    }

    func testUpperMiddleAndLowerVolumes() {
        check([
            Example("進撃の巨人 上", "進撃の巨人", 1),
            Example("進撃の巨人 中", "進撃の巨人", 2),
            Example("進撃の巨人　下", "進撃の巨人", 3),
            Example("進撃の巨人 上巻", "進撃の巨人", 1),
            Example("進撃の巨人下巻", "進撃の巨人", 3),
            Example("進撃の巨人（中） (ヤングジャンプコミックス)", "進撃の巨人", 2),
            Example("進撃の巨人 - 下 (2021)", "進撃の巨人", 3),
            Example("Blade Runner 2049 上", "Blade Runner 2049", 1),
            // The number is the volume, whichever half this is.
            Example("作品 3 下", "作品", 3),
            // Part of the name.
            Example("崖の上", "崖の上", nil),
            Example("夢の中", "夢の中", nil),
            Example("上", "上", nil),
            Example("(上)", "(上)", nil),
        ])
    }

    func testEditionsBehindTheVolume() {
        check([
            Example("鬼滅の刃 23巻 特装版", "鬼滅の刃", 23),
            Example("鬼滅の刃 23巻特装版", "鬼滅の刃", 23),
            Example("鬼滅の刃23巻限定版", "鬼滅の刃", 23),
            Example("鬼滅の刃（２３）特装版", "鬼滅の刃", 23),
            Example("鬼滅の刃 第23巻 (小冊子付き限定版)", "鬼滅の刃", 23),
            Example("鬼滅の刃 23 画集付き特装版 (ジャンプコミックス)", "鬼滅の刃", 23),
            Example("鬼滅の刃 23巻 (2020) 新装版", "鬼滅の刃", 23),
            Example("Akira Vol. 3 完全版", "Akira", 3),
            Example("進撃の巨人 上 完全版", "進撃の巨人", 1),
            Example("進撃の巨人 上巻特装版", "進撃の巨人", 1),
            // Without a volume the edition tells the series apart.
            Example("AKIRA 完全版", "AKIRA 完全版", nil),
            Example("らんま 新装版 3", "らんま 新装版", 3),
            Example("Blade Runner 2049 完全版", "Blade Runner 2049 完全版", nil),
        ])
    }

    func testChapterRanges() {
        check([
            Example("Akira c001-010", "Akira", 1),
            Example("Akira c011-c020 (Digital)", "Akira", 11),
            Example("Akira - Ch. 21–30", "Akira", 21),
            Example("Akira Chapters 5.5-7", "Akira", 5.5),
            Example("Akira v03 c020-030", "Akira", 3),
            Example("Magic 1-10", "Magic 1-10", nil),
        ])
    }

    func testYearsAreNeverVolumes() {
        check([
            Example("Chainsaw Man (2021)", "Chainsaw Man", nil),
            Example("Chainsaw Man （２０２１）", "Chainsaw Man", nil),
            Example("Chainsaw Man #2021", "Chainsaw Man #2021", nil),
            Example("Chainsaw Man v1999", "Chainsaw Man v1999", nil),
            Example("2001", "2001", nil),
            Example("(2001)", "(2001)", nil),
            Example("Blade Runner 2049", "Blade Runner 2049", nil),
            Example("年鑑 2020巻", "年鑑 2020巻", nil),
            // Just outside of the range.
            Example("Chapters 第1899話", "Chapters", 1899),
            Example("Chapters 第2100話", "Chapters", 2100),
        ])
    }

    func testTitlesWithoutLabelsStayAsTheyAre() {
        check([
            Example("Digital", "Digital", nil),
            Example("Web of Lies", "Web of Lies", nil),
            Example("Spider (Webbed Edition X)", "Spider", nil),
            Example("The Voyage (Webster)", "The Voyage (Webster)", nil),
            Example("Volume", "Volume", nil),
            Example("", "", nil),
        ])
    }

    func testDisplayTitleKeepsTheVolumeAndTheYear() {
        XCTAssertEqual(MangaItem(title: "作品（１） (FEEL COMICS)").displayTitle, "作品（１）")
        XCTAssertEqual(MangaItem(title: "Akira 01 (1988)").displayTitle, "Akira 01 (1988)")
        XCTAssertEqual(MangaItem(title: "作品（１） (FEEL COMICS)").inferredImprint, "FEEL COMICS")
    }
}

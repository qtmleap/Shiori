@testable import ShioriCore
import XCTest

final class ComicInfoParsingTests: XCTestCase {
    private func info(_ fields: String) -> ComicInfo? {
        ComicInfo(xml: "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<ComicInfo xmlns:xsi=\"x\">\(fields)</ComicInfo>")
    }

    func testFields() {
        struct Row {
            let name: String
            let fields: String
            let expected: ComicInfo

            init(_ name: String, _ fields: String, _ expected: ComicInfo) {
                (self.name, self.fields, self.expected) = (name, fields, expected)
            }
        }
        let table = [
            Row(
                "Japanese",
                "<Title>旅立ち</Title><Series>栞の旅路</Series><Number>3</Number><Writer>山田 太郎</Writer>",
                ComicInfo(title: "旅立ち", series: "栞の旅路", number: 3, author: "山田 太郎"),
            ),
            Row(
                "English, escaped and padded",
                "<Series>\n Tom &amp; Jerry &#x2014; X </Series><Number> 012 </Number><Writer>A, B</Writer>",
                ComicInfo(series: "Tom & Jerry — X", number: 12, author: "A, B"),
            ),
            Row("Korean", "<Series>작품</Series><Number>1.5</Number>", ComicInfo(series: "작품", number: 1.5)),
            Row("full-width number", "<Number>１２</Number>", ComicInfo(number: 12)),
            Row("both creators", "<Writer>大場つぐみ</Writer><Penciller>小畑健</Penciller>", ComicInfo(author: "大場つぐみ, 小畑健")),
            Row("only the penciller", "<Writer/><Penciller>小畑健</Penciller>", ComicInfo(author: "小畑健")),
            Row("volume without a number", "<Volume>4</Volume>", ComicInfo(number: 4)),
            Row("number before volume", "<Volume>4</Volume><Number>9</Number>", ComicInfo(number: 9)),
            Row("year as the volume", "<Volume>2003</Volume>", ComicInfo()),
            Row("year as the number", "<Number>2003</Number><Volume>2</Volume>", ComicInfo(number: 2)),
            Row("element names in any case", "<series>S</series><NUMBER>2</NUMBER>", ComicInfo(series: "S", number: 2)),
            Row("empty", "<Title> </Title><Series/>", ComicInfo()),
            Row("nested ones do not count", "<Pages><Page Image=\"0\"><Title>p</Title></Page></Pages>", ComicInfo()),
        ]
        for row in table {
            XCTAssertEqual(info(row.fields), row.expected, row.name)
        }
        for number in ["", "x", "-1", "1a", "1e3", "nan", "0x10", "½", "1,5"] {
            XCTAssertNil(info("<Number>\(number)</Number>")?.number, number)
        }
    }

    func testOtherDocumentsAreNoComicInfo() {
        for xml in ["", "no xml", "<package><Series>S</Series></package>"] {
            XCTAssertNil(ComicInfo(xml: xml), xml)
        }
        XCTAssertEqual(ComicInfo(xml: "\u{FEFF}<ComicInfo><Series>S</Series></ComicInfo>")?.series, "S", "byte order mark")
    }

    func testOutermostFileOfTheArchiveCounts() throws {
        func comicInfo(_ path: String, _ series: String) -> EPUBFixtures.Entry {
            EPUBFixtures.text(path, "<ComicInfo><Series>\(series)</Series></ComicInfo>")
        }
        let table: [(entries: [EPUBFixtures.Entry], series: String?)] = [
            ([comicInfo("ComicInfo.xml", "root")], "root"),
            ([comicInfo("a/b/ComicInfo.xml", "deep"), comicInfo("z/comicinfo.XML", "folder")], "folder"),
            ([comicInfo("__MACOSX/ComicInfo.xml", "junk")], nil),
            ([comicInfo("NotComicInfo.xml", "other")], nil),
            ([], nil),
        ]
        for row in table {
            let document = try openArchive([EPUBFixtures.image("1.png")] + row.entries)
            XCTAssertEqual(document.metadata.series, row.series)
            XCTAssertEqual(document.imagePaths, ["1.png"])
        }
    }

    func testOversizedFileIsIgnored() throws {
        let padding = String(repeating: " ", count: ComicInfo.maxBytes)
        let document = try openArchive([
            EPUBFixtures.image("1.png"),
            EPUBFixtures.text("ComicInfo.xml", "<ComicInfo><Series>S</Series>\(padding)</ComicInfo>"),
        ])
        XCTAssertNil(document.metadata.series)
        XCTAssertEqual(document.pageCount, 1)
    }

    func testStructureCacheKeepsTheMetadata() throws {
        let url = try writeArchive([
            EPUBFixtures.image("1.png"),
            EPUBFixtures.text("ComicInfo.xml", "<ComicInfo><Series>S</Series><Number>2</Number><Writer>W</Writer></ComicInfo>"),
        ], named: "Comic.cbz")
        _ = try EPUBParser.open(url: url)
        let fingerprint = try XCTUnwrap(EPUBFileFingerprint(url: url))
        XCTAssertNotNil(EPUBMetaStore.load(fingerprint: fingerprint))
        let metadata = try EPUBParser.open(url: url).metadata
        XCTAssertEqual(metadata.series, "S")
        XCTAssertEqual(metadata.volumeNumber, 2)
        XCTAssertEqual(metadata.author, "W")
    }
}

@MainActor
final class ComicInfoImportTests: MockDeviceTestCase {
    func testImportPrefersComicInfoAndFallsBackToTheFileName() async throws {
        struct Import {
            let file: String
            let fields: String
            let title: String
            let series: String
            let volume: Double?
            let author: String?
        }
        let device = try await makeDevice(makeServer([:]))
        let table = [
            Import(
                file: "scan_0001.cbz",
                fields: "<Title>Romance Dawn</Title><Series>One Piece</Series><Number>1</Number><Writer>Eiichiro Oda</Writer>",
                title: "Romance Dawn", series: "One Piece", volume: 1, author: "Eiichiro Oda",
            ),
            Import(
                file: "One Piece v02 (2003) (Digital).zip", fields: "<Title>Buggy</Title><Penciller>Eiichiro Oda</Penciller>",
                title: "Buggy", series: "One Piece", volume: 2, author: "Eiichiro Oda",
            ),
            Import(
                file: "栞 第3巻.cbz", fields: "<Series>栞の旅路</Series>",
                title: "栞 第3巻", series: "栞の旅路", volume: 3, author: nil,
            ),
            Import(
                file: "Death Note 4.cbz", fields: "<Writer>大場つぐみ</Writer><Penciller>小畑健, 大場つぐみ</Penciller>",
                title: "Death Note 4", series: "Death Note", volume: 4, author: "大場つぐみ, 小畑健",
            ),
        ]
        for row in table {
            let url = try writeArchive([
                EPUBFixtures.image("1.png"), EPUBFixtures.text("ComicInfo.xml", "<ComicInfo>\(row.fields)</ComicInfo>"),
            ], named: row.file)
            let item = try await device.store.importLocalEPUB(from: url)
            XCTAssertEqual(item.title, row.title, row.file)
            XCTAssertEqual(item.seriesName, row.series, row.file)
            XCTAssertEqual(item.volumeNumber, row.volume, row.file)
            XCTAssertEqual(item.author, row.author, row.file)
        }
    }
}

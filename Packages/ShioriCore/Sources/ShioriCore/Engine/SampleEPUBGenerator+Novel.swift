import Foundation

/// A chapter of a sample novel. Paragraphs mark readings as in Aozora Bunko: `｜栞《しおり》`.
struct SampleNovelChapter: Sendable {
    let title: String
    let paragraphs: [String]
}

extension SampleEPUBGenerator {
    private static let verticalStyleSheet = """
    @charset "UTF-8";
    html {
      writing-mode: vertical-rl;
      -webkit-writing-mode: vertical-rl;
      -epub-writing-mode: vertical-rl;
    }
    body { margin: 0; font-family: serif; line-height: 1.9; }
    h1 { font-size: 1.3em; margin: 0 0 0 2em; }
    p { margin: 0; }
    rt { font-size: 0.5em; }
    """

    /// A cover followed by one reflowable page per chapter.
    static func writeNovel(spec: SampleSpec, to writer: SampleEPUBWriter) throws {
        try writer.add(renderCoverPage(spec: spec), at: "OEBPS/images/cover.jpg", compress: false)
        try writer.add(verticalStyleSheet, at: "OEBPS/styles/vertical.css")
        try writer.add(
            document(title: spec.title, body: "<div><img src=\"../images/cover.jpg\" alt=\"表紙\"/></div>"),
            at: "OEBPS/text/cover.xhtml",
        )
        var manifest = [
            "    <item id=\"cover-image\" href=\"images/cover.jpg\" media-type=\"image/jpeg\" properties=\"cover-image\"/>",
            "    <item id=\"css\" href=\"styles/vertical.css\" media-type=\"text/css\"/>",
            "    <item id=\"cover\" href=\"text/cover.xhtml\" media-type=\"application/xhtml+xml\"/>",
        ]
        var spine = ["    <itemref idref=\"cover\"/>"]
        var navigation = ["      <li><a href=\"text/cover.xhtml\">表紙</a></li>"]
        for (index, chapter) in spec.chapters.enumerated() {
            let (id, path) = ("chapter\(index + 1)", "text/chapter_\(index + 1).xhtml")
            let paragraphs = chapter.paragraphs.map { "  <p>\(rubyMarkup($0))</p>" }.joined(separator: "\n")
            try writer.add(
                document(title: chapter.title, body: "<h1>\(chapter.title)</h1>\n\(paragraphs)"),
                at: "OEBPS/\(path)",
            )
            manifest.append("    <item id=\"\(id)\" href=\"\(path)\" media-type=\"application/xhtml+xml\"/>")
            spine.append("    <itemref idref=\"\(id)\"/>")
            navigation.append("      <li><a href=\"\(path)\">\(chapter.title)</a></li>")
        }
        try writer.finish(
            spec: spec,
            metadata: """
                <meta property="rendition:layout">reflowable</meta>
                <meta name="primary-writing-mode" content="vertical-rl"/>
            """,
            manifest: manifest,
            spine: spine,
            navigation: navigation,
        )
    }

    /// `｜栞《しおり》` → `<ruby><rb>栞</rb><rt>しおり</rt></ruby>`
    static func rubyMarkup(_ text: String) -> String {
        text.replacing(#/｜([^《]+)《([^》]+)》/#) { "<ruby><rb>\($0.1)</rb><rt>\($0.2)</rt></ruby>" }
    }

    private static func document(title: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="ja" lang="ja">
        <head>
          <meta charset="UTF-8"/>
          <title>\(title)</title>
          <link rel="stylesheet" type="text/css" href="../styles/vertical.css"/>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    // MARK: - Text

    /// Written for Shiori.
    static let verticalNovel = SampleSpec(
        fileName: "sample_shiori_novel.epub",
        title: "雨宿りの古書店",
        seriesName: "雨宿りの古書店",
        volumeNumber: nil,
        author: "汐里 工房",
        accentHex: 0x5B7F6B,
        secondaryHex: 0x2B2F45,
        subtitle: "縦書きで読む小さな物語",
        pageCount: novelChapters.count + 1,
        chapters: novelChapters,
    )

    private static let novelChapters = [
        SampleNovelChapter(title: "一　雨の路地", paragraphs: [
            "　｜夕立《ゆうだち》は、駅を出て三つ目の角を曲がったところで降りはじめた。",
            "　｜傘《かさ》を持たない｜澪《みお》は、｜鞄《かばん》を胸に抱えて｜路地《ろじ》へ駆けこんだ。石畳を｜叩《たた》く雨の音が、たちまち町じゅうの物音を消してしまう。",
            "　｜軒先《のきさき》を探して顔を上げると、古い木の看板が目に入った。",
            "　――｜雨宿《あまやど》り古書店。",
            "　こんな店があっただろうか。毎日のように通る道なのに、見覚えがない。｜硝子戸《がらすど》の向こうには、｜橙色《だいだいいろ》の明かりがひとつ、静かに｜灯《とも》っていた。",
            "「どうぞ。降っているあいだは、開いていますから」",
            "　中から声がした。澪は濡れた靴を気にしながら、そっと戸を引いた。",
            "　紙と、木と、かすかな｜珈琲《コーヒー》の｜匂《にお》い。天井まで届く｜本棚《ほんだな》が、奥へ奥へと続いている。",
        ]),
        SampleNovelChapter(title: "二　栞の声", paragraphs: [
            "　店主は、｜白髪《しらが》をきちんと｜撫《な》でつけた小柄な老人だった。",
            "「お好きな本を、お好きなところから。ここの本にはみな、｜栞《しおり》が｜挟《はさ》んであります」",
            "　澪は｜藍色《あいいろ》の｜背表紙《せびょうし》に指をかけた。開いた｜頁《ページ》には、赤い栞紐が一本、まっすぐに横たわっている。",
            "「前に読んだ人が、置いていった栞ですか」",
            "「ええ。続きを読みに戻るつもりで、それきりになった人の栞です。ですから、栞は待っているのですよ」",
            "　老人はそう言って、｜湯気《ゆげ》の立つ｜茶碗《ちゃわん》を机に置いた。",
            "　澪は｜椅子《いす》に腰をおろし、栞の挟まれた頁から読みはじめた。知らない誰かが立ち止まった、その｜一行《いちぎょう》から。",
            "　それは、遠い海辺の町で｜灯台《とうだい》を守る少女の話だった。読むほどに雨の音は遠のき、かわりに｜潮騒《しおさい》が聞こえてくる。",
            "　ふと、｜余白《よはく》に鉛筆の小さな文字を見つけた。",
            "「いつか、続きを」",
            "　｜懐《なつ》かしい字だ、と澪は思った。幼いころ、毎晩本を読んでくれた｜祖母《そぼ》の字に、よく似ていた。",
        ]),
        SampleNovelChapter(title: "三　晴れ間", paragraphs: [
            "　最後の頁を閉じたとき、雨はもう上がっていた。",
            "　｜窓辺《まどべ》に薄い光が差し、本棚の｜埃《ほこり》が金色に舞っている。澪は藍色の本を両手で持って、店主の前に立った。",
            "「この本を、ください」",
            "「お代は結構です。そのかわり――」",
            "　老人は赤い栞紐を｜指先《ゆびさき》でととのえ、最初の頁に挟みなおした。",
            "「今度は、あなたの栞を。忘れたころに、また開いてやってください」",
            "　外へ出ると、｜水溜《みずた》まりに空が映っていた。｜虹《にじ》の端が、路地の向こうの屋根にかかっている。",
            "　礼を言おうと振り返ると、そこには古い｜煉瓦《れんが》の壁があるばかりだった。看板も、橙色の明かりも、どこにもない。",
            "　けれど鞄の中には、たしかに一冊の本の重みがある。",
            "　澪は歩きだした。今夜は、栞のところから読もう。｜物語《ものがたり》の続きは、いつでもそこで待っている。",
        ]),
    ]
}

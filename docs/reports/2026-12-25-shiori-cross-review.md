# Shiori 機能比較・コードクロスレビュー

個別レポート ｜ [Neon・リーダー](2026-12-25-shiori-neon-review.md) ｜ [Opus・同期と永続化](2026-12-25-shiori-opus-review.md) ｜ [Astra・取込とCI](2026-12-25-shiori-astra-review.md)

2026-12-25 ｜ iOS・iPadOS ｜ 基準コミット `c68eab4` とレビュー時点の未コミット・未追跡ファイル

**機能 6.2 / 10、コード品質 7.8 / 10。** Jellyfinに蔵書を置き、漫画を見開きで読む人には、表示補正と本棚の使いやすさが魅力になる。一方、複数端末で続きを読もうとすると、進捗の送受信に問題がある。端末に本を持っている人は、ファイルを選んで取り込むところでつまずく。公開前は進捗・お気に入り・ダウンロードの信頼性を優先したい。

## 1. 採点方法と結果

Neon（Gemini 4 Neon）、Opus（Claude Opus 5.6）、Astra（GPT-6.3 Astra）が独立して評価した。全員が全体を見た上で、順にリーダー、同期と永続化、取込・本棚・CIを重点確認した。競合の公開仕様を参考に、実装の広さと利用時の信頼性を10点満点で評価した。実測ベンチマークやユーザー調査の点数ではない。

| 項目 | Neon | Opus | Astra | 平均 | 判断の根拠 |
|---|---:|---:|---:|---:|---|
| 漫画操作 | 7.5 | 8 | 9 | **8.2** | 見開き補正、左右開き、余白カット、ルーペ、縦スクロール。iPhoneは縦向き限定 |
| 文字EPUB | 6 | 6 | 7 | **6.3** | 縦組み、縦中横、書体とサイズ調整。ルビと章内位置の保存に課題 |
| 対応形式・取込 | 4 | 3 | 3 | **3.3** | EPUB・画像ZIP/CBZの解析はある。ファイル選択の導線、PDF・RAR系の閲覧がない |
| Jellyfin連携 | 8 | 6 | 8 | **7.3** | Quick Connect、一覧の分割取得と整合確認、更新通知。端末間の読書位置引継ぎが弱い |
| 本棚・蔵書管理 | 8 | 8 | 8 | **8.0** | 木目棚、作者・シリーズ分類、カスタム棚、しおりとメモ。シリーズ順に問題 |
| オフライン・同期 | 7.5 | 4 | 6 | **5.8** | 端末内の保存失敗には備えている。通信失敗時の再送と競合解決が不足 |
| アクセシビリティ | 4 | 4 | 5 | **4.3** | 本文と文字設定に読み上げ用ラベル。ページ操作の代替手段、文字拡大、視差効果の軽減への対応が限定的 |
| コード品質 | 8.5 | 8 | 7 | **7.8** | Coreの分離とテストが強い。未接続の処理、API連携とCIに検証漏れ |

機能点は上位7項目×3者の単純平均（130÷21）。コード品質は別集計（23.5÷3）。全8項目を等しく扱う場合は **6.4 / 10**（153.5÷24）。各平均は最後に小数第1位に丸めた。各自の総評は採点範囲が異なるため計算に含めていない。

**評価が割れた理由。** 同期でNeonが高く評価したのは、SwiftDataへの書き込みをまとめ、失敗時に再処理する設計。Opusが重く見たのは、端末内に保存した変更がサーバーと食い違った後の挙動。Astraは取得できても開けない本を指摘した。どれも両立するため、端末の保存処理は維持し、通信失敗と再接続を優先的にテストする。平均点だけで公開可否を判断しない。

## 2. 競合を選ぶ場面ごとの比較

競合は各社のApp Store掲載内容で確認した。プランごとの制約、同一端末での速度・画質・操作感は未検証。

| 利用場面と比較先 | Shioriの良い点 | 不利な点と改善案 |
|---|---|---|
| 自宅サーバーの蔵書を読む ｜ [Glassy Comics](https://apps.apple.com/id/app/glassy-comics-comic-reader/id6758964136?platform=ipad) | JellyfinのQuick Connectと蔵書変更の自動反映に、日本語の縦組みを組み合わせられる | 競合もJellyfinに対応し、KomgaやiCloudも提供。まず2台で続きを読めることを保証したい |
| 大量の自炊漫画を読む ｜ [YACReader](https://apps.apple.com/us/app/yacreader-comic-reader/id635717885) | 表紙単独、見開きのずれ補正、操作プリセットで作品に合わせやすい | 右開き・見開き・縦スクロール・余白カットは競合にもある。PDF、RAR/CBR、PCからのストリーミングでは競合が優勢 |
| スマホでコマを追う ｜ [Panels](https://apps.apple.com/us/app/panels-comic-reader/id1236567663) | ルーペや色調調整、端末に合わせた画像圧縮を選べる | 競合のコマ検出、OPDS経由の閲覧、キャッシュ容量管理には差がある。小画面向けに横向きとコマ移動を検討 |
| 日本語の小説と漫画を併読する ｜ [i文庫HD](https://apps.apple.com/jp/app/i%E6%96%87%E5%BA%ABhd/id369111608) | Jellyfinの本棚から縦書きEPUBも画像漫画も開ける | 競合は文章選択によるマーカー、青空文庫、TXT・PDF・RARに対応。Shioriではルビ、章途中からの再開、本文検索の順に改善したい |

**最短で利用者を増やす候補**は、[既存のローカル取込処理](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Import.swift#L79)を[本棚の追加メニュー](../../Shiori/Views/Bookshelf/BookshelfView+Toolbar.swift#L90)に接続すること。サーバー未設定でも「ファイル」からEPUB・CBZを選び、オフラインで再度開けるところまでを完了条件とする。形式名の推定や表紙の抽出だけでは対応形式に数えない。

## 3. コードレビューと修正順

P1はデータや読書状態の消失・誤記録に直結するため公開前に対処する項目。P2は操作の不整合と回帰の防止。実行して再現したものは明記し、その他は静的なコード追跡による判定とした。

### P1-1　途中まで読んだ位置がJellyfin側で消え得る

[進捗送信](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinClient+ProgressSync.swift#L35)はUserDataに位置を送った後、未読了ならPlayedItemsをDELETEする。Jellyfin 10.10.7では[既読解除処理](https://github.com/jellyfin/jellyfin/blob/v10.10.7/Jellyfin.Api/Controllers/PlaystateController.cs#L485)から[MarkUnplayed](https://github.com/jellyfin/jellyfin/blob/v10.10.7/MediaBrowser.Controller/Entities/BaseItem.cs#L1715-L1728)を呼び、位置を0に戻す。さらに[位置の変換関数](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinClient+ProgressSync.swift#L96)を受信時に使う経路も見つからない。実サーバーとの往復は未検証。

- 通常保存と明示的な未読化を分離し、同じ本の送信順を保証する。サーバーの途中位置も、端末側の未送信変更を守りながら取り込む。
- 100ページ中10ページで閉じ、サーバーを再取得して位置が残ること、別端末が同じ位置から開くこと、遅延した古い送信が読了を取り消さないことを検証する。

### P1-2　圏外で付けたお気に入りが同期で元に戻る

[端末の更新](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+ReadingProgress.swift#L126)後、[送信失敗](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinClient+ProgressSync.swift#L14)を破棄する。[一覧反映](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinReconciliationModels.swift#L113)ではサーバー側の値があれば置き換える。取得中にユーザーが変更した場合も古い値が勝ち得る。

- アカウント・本・項目ごとに未送信の最新値を永続化する。同じ世代の送信成功を確認するまで一覧同期による上書きを防ぐ。
- 圏外で変更→再起動→古い一覧を取得→再接続の順で値が残り、再送後に未送信記録だけが消えることを確認する。

### P1-3　開けないファイルをダウンロード済みにできる

[受信完了処理](../../Packages/ShioriCore/Sources/ShioriCore/Services/DownloadManager+SessionDelegate.swift#L184)でHTTPステータスを確認せず、[書籍解析](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Downloads.swift#L55)に失敗してもページ数0として後続処理を続ける。エラー本文や壊れたZIPでも保存成功に見える。

- 一時ファイルの段階でHTTP成功と書籍の可読性を確認してから差し替える。失敗時は正常な旧ファイルを残す。
- 404、500、200のHTML、破損ZIP、正常CBZで、保存状態・エラー表示・再試行を確認する。

### P1-4　文字EPUBの章内位置と読了判定が一致しない

[章内位置](../../Shiori/Views/Reader/TextChapterRepresentable.swift#L10)は[画面内の状態](../../Shiori/Views/Reader/ReaderView.swift#L58)に留まる。[開いた直後の保存](../../Shiori/Views/Reader/ReaderView+Actions.swift#L42)と[通常保存](../../Shiori/Views/Reader/ReaderView+Actions.swift#L224)では文書ページ単位の情報しか渡さず、[最終ページ判定](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+ReadingProgress.swift#L13)で読了になる。長い章が文書上の1ページなら、開いただけで読了し得る。逆に[見開きの先頭ページ](../../Shiori/Views/Reader/ReaderView.swift#L217)を保存すると最終見開きで読了にならない場合がある。

- 再開位置と読了条件を分ける。文字は章と章内位置を保存し、末尾への到達を判定する。漫画は表示中の末尾ページも使う。
- 1章の長編を開いた直後、章の60%で再起動、文字サイズ変更、全5ページで最後の2ページを見開き表示する場合を検証する。

### P2　操作とテストの不整合

| 指摘 | 根拠と影響 | 修正・確認方法 |
|---|---|---|
| Webtoonの回転テスト失敗（再現） | [テスト](../../ShioriTests/ShioriTests+WebtoonText.swift#L187)は横幅800・高さ390への変更後、読書位置62%の復元待ちで失敗。[復元処理](../../Shiori/Views/Reader/WebtoonTextFeed.swift#L186)が関係する可能性がある | スクロール領域数、高さ、コンテンツ長、位置を別々に記録。テストのレイアウト条件と製品の位置ずれを切り分ける |
| シリーズ順が選択を反映しない | [本棚](../../Shiori/Views/Bookshelf/BookshelfView.swift#L101)でソート後、[再グループ化](../../Packages/ShioriCore/Sources/ShioriCore/Services/CatalogComputation.swift#L144)で活動日時順に戻す | グループにも選択順を適用。名前順と日時順が逆の2シリーズで巻順も確認 |
| 設定と動作に差がある | [ページ遷移](../../Shiori/Views/Reader/PageCurlContainer.swift#L56)はカール以外をスクロールにする。[iPhoneの向き](../../Shiori/Info.plist#L52)は縦限定 | フェードを実装するか選択肢を整理。横向き対応時は見開きと位置復元をセットで検証 |
| ルビが消える | [XHTML走査](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBParser+XHTMLContentWalker.swift#L14)でrt・rpを読み飛ばす | 本文と読みを関連付けて保持し、縦横組みの両方で重複・欠落を確認 |
| Coreの9件がCI対象外 | [CI](../../.github/workflows/integration.yaml#L278)の[共有スキーム](../../Shiori.xcodeproj/xcshareddata/xcschemes/Shiori.xcscheme#L30)はShioriTestsのみ | パッケージのディレクトリからCoreを別実行し、永続化失敗テスト5件を含む結果をCIに残す |

## 4. 維持したい設計と検証範囲

- [ShioriCore](../../Packages/ShioriCore/Package.swift)に解析・同期・保存を分離している。[自動同期](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryAutoSyncCoordinator.swift)や[保存失敗テスト](../../Packages/ShioriCore/Tests/ShioriCoreTests/PersistenceFailureTests.swift)のように、失敗後の挙動をUIから独立して検証できる。この形式をネットワーク送信にも広げたい。
- アプリ、Core、各テスト、Xcode設定、CI、READMEを横断。Swift 167ファイル、26,782行。最長395行。件数は作業ツリー基準で、未追跡分は基準コミットだけでは再現できない。
- SwiftLintの厳格チェック、SwiftFormatの検査、git diff --checkは通過。動作検証はiOS 18.6のシミュレータ。実機、実Jellyfin、VoiceOverの通し操作、大規模蔵書での速度は未検証。

| 実行対象 | 結果 |
|---|---|
| ShioriCoreをパッケージから単独実行 | iPhone 16で9件成功 |
| ShioriTestsから画像圧縮2件を除外 | iPad Pro 11インチ（M4）で101件中100件成功、1件失敗 |
| Webtoonの失敗ケースだけを再実行 | 同じiPadとiPhone 16で各1回、いずれも187行目の回転待ちでタイムアウト |
| 画像圧縮2件 | 一括最適化がHEIFエンコード中に長時間を要し、マシン高負荷のため全体実行を中断。圧縮後の可読性テストと合わせ合否未確定 |

合計112件のうち、重複する再実行を除いて**109件成功、1件失敗、2件未確定**。署名無効での実行時にKeychainの権限警告も記録された。回転テストとの因果関係は未確認。圧縮時間を性能評価には用いていない。

## 5. 推奨する順序

1. **読書データを守る。** P1の4件を修正し、オフライン復帰、2端末間の再開、破損ファイル、章末の回帰テストを追加する。
2. **公開判断に使えるテストにする。** 回転テストの失敗を解消し、圧縮2件を再実行する。CoreのテストもCIに組み込む。
3. **最初の1冊を開きやすくする。** ファイル取込を接続し、VoiceOverで本の選択からページ送りまで完結できるようにする。
4. **対象読者に合わせて拡張する。** 自炊漫画にはPDF・CBRと横向き、日本語小説にはルビ・本文検索・選択操作を優先する。

## 6. 評価項目ごとの改善案と完了条件

3者の指摘をもとに、最初に行う変更と確認方法を整理した。個別レポートの提案には未再現のものもある。特にジェスチャーの競合は、修正前に端末で再現条件を確かめる。

| 評価項目 | 最初に行う変更 | 完了の判断基準 |
|---|---|---|
| 漫画操作 | 拡大中は画像の移動を優先し、等倍でページ送りを復帰する。ルーペの対象がない画面では起動させず、表示モード変更時に解除する | 拡大して四隅まで移動してもページが変わらず、等倍に戻すとめくれる。縦スクロールに切り替えても操作が止まらない |
| 文字EPUB | 章と章内の文字位置を保存し、再レイアウト後に該当箇所を開く。ルビは親文字と対で保持する | 章の途中で終了し、再起動して文字サイズや縦横組みを変えても同じ一文が見える。最終章の冒頭で読了にならない |
| 対応形式・取込 | 本棚に「ファイルから追加」を設け、既存の取込処理に接続。未対応形式と破損ファイルで案内を分ける | サーバー未設定でEPUB・CBZを取り込み、再起動後も読める。失敗した本が棚に残らない |
| Jellyfin連携 | 通常の位置保存と未読へのリセットを分け、本ごとに送信を直列化。受信した位置も反映する | 端末Aで途中まで読み、端末Bで続きを開ける。遅れて届いた古い更新で読了が取り消されない |
| 本棚・蔵書管理 | シリーズ化した後に選択中の並び順を適用し、各シリーズ内の巻順は保つ | 名前順と最終閲覧順が逆の2シリーズで表示を切り替え、検索後にも選択した順序が保たれる |
| オフライン・同期 | 未送信の変更を端末に保存して再接続時に再送。通信と書籍解析が成功してからダウンロード済みにする | 圏外で変更し再起動してもお気に入りが残る。再取得が失敗しても以前の正常な本を読める |
| アクセシビリティ | ページ送りと戻る操作をVoiceOverのアクションに追加。文字拡大に追従し、視差効果を減らす設定時はカールを抑える | VoiceOverだけで本を選び、ページを移動し、しおりを付けて棚に戻れる。最大文字サイズでも主要ボタンが隠れない |
| コード品質 | CoreをCIに追加し、進捗APIの送信順と失敗時の処理を自動テスト化する。回転テストでは失敗した条件を個別に出力する | CIでCoreの9件と追加した回帰テストの結果を確認できる。回転テストが失敗した場合に表示サイズと位置のどちらが原因か判別できる |

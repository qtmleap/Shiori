# Shiori 個別レビュー ｜ Opus（Claude Opus 5.6）

2026-12-25 ｜ [統合評価・改善案](2026-12-25-shiori-cross-review.md) ｜ 重点確認は同期と永続化

> 編集注記　以下は各担当者が独立して行った静的レビューの回答。見出しとリンクを整理した。性能値や競合に関する記述は担当者の見解を含み、実測・実機検証済みとは限らない。テスト実行結果と優先順位は統合版を参照。

未コミット・未追跡分を含む作業ツリーを、読み取りだけで確認しました。ビルド、テスト、実機確認はしていません。指摘はコードを追った結果です。1のサーバー側の挙動は、Jellyfin本体のソース(v10.10.7とmaster)でも確認しました。

**結論:** 漫画の閲覧と本棚は競合並みです。一方、進捗とお気に入りの同期には、データが消える・戻る不具合があります。リリース前に1と2の修正が必要です。

## 採点(各10点)

| 項目 | 点 | 根拠 |
|---|---|---|
| 競合との機能比較(総合) | 6 | 漫画表示は同等、取込と形式で大きく劣る |
| 漫画操作 | 8 | 見開き補正、カール、縦スクロール、ルーペ、余白カット、3種の操作モード。見開き時の読了判定に不具合(3) |
| 文字EPUB | 6 | 縦書き、縦中横、ページ分割は良い。ルビは読み飛ばされ、章内位置は保存されない |
| 対応形式・取込 | 3 | 読めるのはZIP系(EPUB/CBZ)のみ。`importLocalEPUB`を呼ぶUIがなく、実質Jellyfinからのダウンロード専用 |
| Jellyfin | 6 | 全件検証つき同期とWebSocket監視は堅い。進捗の送信は壊れ、受信は未実装 |
| 本棚 | 8 | グループ化、並べ替え、カスタム棚、検索が充実 |
| オフライン・同期 | 4 | ローカルの書き込みは堅い。未送信の変更は再送されず、バックグラウンドダウンロードもない |
| アクセシビリティ | 4 | ラベルは15か所ほど。固定サイズのフォントが22か所あり、Reduce Motion対応は見当たらない |
| コード品質 | 8 | 責務分割が明確で、テストは112件、保存失敗の注入テストもある。進捗送信の内容を検証するテストは見当たらない |

## 競合比較

競合側はWeb検索の要約に基づくもので、実機では確認していません。

| | Shiori | [Panels](https://www.panels.app/cbr-reader-ipad) | [i文庫S](https://ibunko.jp/ibunkos/manual/folder_type.html) | [Mihon](https://deepwiki.com/mihonapp/mihon)(Android) |
|---|---|---|---|---|
| 形式 | EPUB/CBZ/ZIP | CBR/CBZ/7z/PDF/画像EPUB | CBZ/CBR/ZIP/RAR/PDF | CBZ/ZIP/EPUB/画像フォルダ |
| 端末内ファイルの取込 | UIなし | Files、SMB、クラウド | USB、クラウド | ローカルフォルダ |
| サーバー・進捗同期 | Jellyfin(送信のみ、不具合あり) | [OPDS](https://www.panels.app/opds-client)でKomga/Kavitaと双方向 | 未確認 | 外部トラッカー |

Shioriの強みは、Jellyfin対応、木目の本棚、縦書きです。

## 機能不具合 上位3件

### 1. 進捗を送るたびに、サーバー側の読書位置が0に戻る(P1)
- **場所:** [JellyfinClient+ProgressSync.swift:35-46](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinClient+ProgressSync.swift#L35)
- **条件:** 未読了の本の進捗を送信したとき、毎回。
- **原因:** 位置をPOSTした直後に`DELETE PlayedItems`を送っています。Jellyfinの`MarkUnplayed`は、位置、再生回数、最終再生日、既読をすべて消します。
- **影響:**
  - 別の端末やクライアントで続きから読めません。
  - 受信用の`progressRatio(from:)`は呼び出し元がなく、サーバーの位置も取り込まれません。
  - サーバーで既読の本を手元の0ページ目から開くと、[開いた時点の保存](../../Shiori/Views/Reader/ReaderView+Actions.swift#L42)で未読了になり、サーバーの既読も消えます。
  - 送信は順序が保証されない別々のTaskなので、古いDELETEが読了通知の後に届く可能性もあります。
- **修正:**
  - 通常の進捗はUserDataのPOSTだけにします。
  - DELETEは明示的に未読へ戻すときに限り、位置の送信より前に送ります。
  - 本ごとに送信を直列化します。
  - 受信は最終閲覧日時を比べて統合します。
- **テスト:** サーバーの挙動を模した`URLProtocol`モックで、次の3点を確認します。
  - 10/100ページを送った後も位置が残る。
  - 送信中に読了しても、最終状態が既読になる。
  - 既読の本を開いただけではDELETEが送られない。

### 2. オフラインや同期中に変えたお気に入りが、次の同期で元に戻る(P1)
- **場所:** [LibraryStore+ReadingProgress.swift:126-140](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+ReadingProgress.swift#L126)、[JellyfinClient+ProgressSync.swift:14](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinClient+ProgressSync.swift#L14)、[JellyfinReconciliationModels.swift:113](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinReconciliationModels.swift#L113)
- **条件:** 圏外やサーバーエラー時に切り替えて、その後に同期が成功したとき。または、一覧の取得後から適用前までに切り替えたとき。
- **原因:** 送信エラーは`try?`で捨てられ、未送信の記録も残りません。同期はサーバーの古い値で無条件に上書きします。
- **影響:** ユーザーの変更が通知なしに消え、SwiftDataにも古い値が保存されます。進捗も失敗時に再送されず、次にその本を読むまでサーバーへ届きません。
- **修正:** 未送信の変更をSwiftDataに保存し、アカウントと本ごとに最新値を持たせます。未送信の項目は同期で上書きせず、送信成功後に消し、再接続時に再送します。
- **テスト:**
  - 送信失敗、アプリ再起動、古いサーバー値での同期を経ても変更が残り、再送後に記録が消える。
  - 一覧取得中に切り替えても変更が残る。

### 3. 読書位置の単位が粗く、読了判定と小説の再開位置が誤る(P2)
- **場所:** [ReaderView.swift:217-223](../../Shiori/Views/Reader/ReaderView.swift#L217)、[LibraryStore+ReadingProgress.swift:12-13](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+ReadingProgress.swift#L12)、[TextChapterRepresentable.swift:10](../../Shiori/Views/Reader/TextChapterRepresentable.swift#L10)
- **条件と影響:**
  - **見開き:** 最後が2ページの見開きだと、保存されるのは手前のページ(n-2)です。普通にめくって読み終えても読了にならず、「続きから読む」に残ります。
  - **文字EPUB(読了):** 1章だけの本は開いた瞬間に読了になります。複数章でも、最終章に入った時点で読了です。
  - **文字EPUB(再開):** 章内の位置はメモリ上にしかなく、閉じて開き直すと章の先頭に戻ります。
- **修正:** 読了は「表示中の最後のページ」で判定し、文字の章は章末到達も条件にします。章内の割合(0〜1)はSwiftDataに保存し、開くときに復元します。
- **テスト:**
  - 表紙単独の5ページ本で、最後の見開き[3,4]を表示すると読了になる。
  - 1章だけの本は、開いただけでは読了にならない。
  - 章の60%で閉じて再起動すると、同じ付近に戻る。

## 次点
- **同じサーバーで別アカウントに切り替えると同期できない:** 前のアカウントの行と[IDが衝突](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibrarySyncPlanner+Reconciliation.swift#L109)します。前の人の本と進捗が表示され続け、新しい側の進捗は送られません。それでも「N冊を同期しました」と出ます。
- **「本棚から削除」したJellyfinの本が次の同期で復活する:** 削除の記録がなく、[行としおりと履歴を消すだけ](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Downloads.swift#L81)なので、進捗のない新しい本として戻ります。
- **本が0冊の状態で再起動するとカスタム棚が消える:** [読み込みが途中で終わり](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Loading.swift#L66)、保存済みの棚が反映されません。次に棚を追加すると、保存データも上書きされます。

修正は1、2、3の順を勧めます。1の受信処理と2の未送信記録は、同じ競合解決の設計にまとめるのが安全です。

# Shiori 個別レビュー ｜ Astra（GPT-6.3 Astra）

2026-12-25 ｜ [統合評価・改善案](2026-12-25-shiori-cross-review.md) ｜ 重点確認は取込・本棚・CI

> 編集注記　以下は各担当者が独立して行った静的レビューの回答。見出しとリンクを整理した。性能値や競合に関する記述は担当者の見解を含み、実測・実機検証済みとは限らない。テスト実行結果と優先順位は統合版を参照。

**総合 6.6/10。** 漫画操作とJellyfin連携が強く、取込と同期の信頼性が課題です。未追跡ファイル・変更差分込みの静的レビューで、ビルド・編集は行っていません。

| 評価項目 | 点数 | 所見 |
|---|---:|---|
| 漫画操作 | 9 | 見開き補正、右左開き、カール、縦スクロール、ルーペが充実 |
| 文字EPUB | 7 | 縦横組み、ページ分割、文字設定を実装。複雑な組版の再現性は未検証 |
| 対応形式・取込 | 3 | EPUB・画像ZIP解析あり。ローカル取込のUI導線なし。PDF・RAR非対応 |
| Jellyfin | 8 | Quick Connect、イベント監視、自動再照合、進捗同期 |
| 本棚 | 8 | 分類・検索・カスタム棚が豊富。シリーズ表示でソート不整合 |
| オフライン・同期 | 6 | 保存・再照合は充実。無効なダウンロードを成功扱い |
| アクセシビリティ | 5 | 本文読み上げ用ラベルあり。ジェスチャーの代替操作が限定的 |
| コード品質 | 7 | Core分離、永続化失敗テストが良好。CIの実行対象に穴 |

競合の[Panels](https://www.panels.app/)はCBR・CBZ・7z・PDF・漫画EPUB、コマ単位移動、クラウド同期に対応。[YACReader](https://apps.apple.com/ph/app/yacreader-comic-reader/id635717885)はフォルダ単位取込に対応。ShioriはJellyfinと日本語縦書きの組み合わせに強みがあります。

### 優先修正3件

1. **P1 取込時に異常レスポンスを保存** — [DownloadManager+SessionDelegate.swift:184](../../Packages/ShioriCore/Sources/ShioriCore/Services/DownloadManager+SessionDelegate.swift#L184)、[LibraryStore+Downloads.swift:55](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Downloads.swift#L55)。HTTP 404・500本文や破損書籍でもDL済になり、開けません。保存前にHTTP成功と解析成功を検証し、失敗時は既存ファイルを保持。404・HTML・破損ZIP・正常CBZで回帰テスト。
2. **P1 本棚の並び替えが無効** — [BookshelfView.swift:101](../../Shiori/Views/Bookshelf/BookshelfView.swift#L101)、[CatalogComputation.swift:144](../../Packages/ShioriCore/Sources/ShioriCore/Services/CatalogComputation.swift#L144)。シリーズ表示でタイトル昇順を選んでも、再グループ化で最終活動日時順に戻ります。グループに選択したソートを適用し、巻内順は維持。タイトル順と活動日時順が逆の2シリーズで検証。
3. **P1 CIがCoreテスト9件を実行しない** — [integration.yaml:278](../../.github/workflows/integration.yaml#L278)、[Shiori.xcscheme:30](../../Shiori.xcodeproj/xcshareddata/xcschemes/Shiori.xcscheme#L30)。実行対象はShioriTestsのみで、未追跡の永続化失敗テスト5件も対象外。Coreテストを共有スキームに追加するか、Simulator向けに別途実行。結果に9件が含まれ、意図的な失敗でCIが落ちることを確認。

加えて、[importLocalEPUB:79](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Import.swift#L79)の呼び出し元がアプリ内にありません。[本棚の追加メニュー:90](../../Shiori/Views/Bookshelf/BookshelfView+Toolbar.swift#L90)にファイル選択を接続するのが、競合との差を縮める最短の改善です。

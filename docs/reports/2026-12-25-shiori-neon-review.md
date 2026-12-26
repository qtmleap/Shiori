# Shiori 個別レビュー ｜ Neon（Gemini 4 Neon）

2026-12-25 ｜ [統合評価・改善案](2026-12-25-shiori-cross-review.md) ｜ 重点確認はリーダーの操作と表示

> 編集注記　以下は各担当者が独立して行った静的レビューの回答。見出しとリンクを整理した。性能値や競合に関する記述は担当者の見解を含み、実測・実機検証済みとは限らない。テスト実行結果と優先順位は統合版を参照。

Shiori 全体（変更・未追跡ファイル含む、`Shiori/` + `Packages/ShioriCore/`）を独立・読み取り専用でクロスレビューしました。

---

### 1. 競合漫画リーダーとの機能比較

| 観点 | Shiori（現状） | 主な競合（Panels / Chunky / YACReader / Kindle / iBunkoS / Apple Books） |
|---|---|---|
| **漫画リーダー描画・操作** | Pure UIKit（カール/スライド/縦スクロール）、GPU 60fps 色調調整、ゼロコピー余白カット、自動見開き検出＋ノド影、3操作プリセット、拡大ルーペ | 同等以上。競合は iPhone 横見開き、音量ボタン/キーボード送り、Guided View（コマ送り）、ズーム中パン抑止、スマートコントラストが標準 |
| **文字EPUB（小説）** | CoreText ページネーション（縦書き `vert`・縦中横対応）＋Webtoon縦書きWebKit、3書体・文字サイズ変更 | Apple Books / Kindle / Marvin はルビ（`<rt>`）、書式/CSS、テキスト選択・ハイライト・辞書・本文検索、章内進捗の永続化＆同期が標準 |
| **対応形式・取込** | EPUB 2/3＋画像ZIP/CBZフォールバックのみ。**ローカル取込UI未接続**（実質 Jellyfin 専用） | Panels / Chunky / YACReader は CBZ/CBR/CB7/PDF/EPUB + Files/AirDrop/OPDS/SMB/WebDAV/Komga/Kavita 対応 |
| **サーバー・同期** | Jellyfin 特化（Quick Connect・検証付き全件差分同期・WebSocket自動同期・DL保護・HEIC端末最適化圧縮） | Jellyfin 向けとしては非常に堅牢。一方、複数端末間の**途中ページ進捗プル同期**・iCloud同期・未DLストリーミング閲覧は未対応 |
| **本棚・管理** | 木目棚/グリッド/リスト、シリーズまとめ、発見タブ、複数色しおり紐＋メモ、Face ID ロック | 一括編集・メタデータ手動編集・タグ/スマート棚・読書統計は競合に一歩譲る |

---

### 2. 項目別評価（各10点満点）

| 項目 | 点数 | 評価根拠 |
|---|---:|---|
| **漫画操作** | **7.5 / 10** | GPU色調・ゼロコピー余白カット・ヘッダ先読み見開き検出・3プリセット・高解像度ズーム差し替えは優秀。一方、ズーム中パン抑止欠落、`フェード`遷移未実装（[PageCurlContainer.swift:54](../../Shiori/Views/Reader/PageCurlContainer.swift#L54) が `.scroll` にフォールバック）、iPhone横向き非対応（[Info.plist:51-54](../../Shiori/Info.plist#L51)）、キーボード/音量キー非対応、冊別設定3項目（`preferredSpreadMode`/`preferredVerticalMode`/`preferredMarginCrop`）が未接続。 |
| **文字EPUB** | **6.0 / 10** | CoreText縦書き（`vert`/縦中横/欧文中央揃え）や挿絵混在の順序抽出は丁寧。しかし章内進捗の永続化なし＋最終章即読了不具合、ルビ完全破棄（[EPUBParser+XHTMLContentWalker.swift:12-14](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBParser+XHTMLContentWalker.swift#L12) で `rt`/`rp` を `skippedTags` 除外）、装飾/CSS破棄、検索・ハイライト・辞書なし、横書き時にHUDスライダー方向が本の綴じ方向と逆転する問題あり。 |
| **対応形式/取込** | **4.0 / 10** | EPUB 2/3＋ZIP画像フォールバック・WebP/HEIC対応は良いが、PDF/CBR/CB7非対応。さらに [LibraryStore+Import.swift:79](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Import.swift#L79) の `importLocalEPUB` を呼ぶ UI（`.fileImporter` / `.onOpenURL` / `CFBundleDocumentTypes`）が存在せずローカル本を取り込めない。DL保存名も `.epub` 固定（[DownloadManager+SessionDelegate.swift:124](../../Packages/ShioriCore/Sources/ShioriCore/Services/DownloadManager+SessionDelegate.swift#L124)）。 |
| **Jellyfin** | **8.0 / 10** | Quick Connect、ページング整合検証（`JellyfinBookSnapshot`）、所有権スコープ付き可逆リコンシリエーション、WebSocket `LibraryChanged` 自動同期（デバウンス＋指数バックオフ）の設計品質が高い。減点はサーバー側途中ページ進捗のローカル引き戻し未実装（[JellyfinReconciliationModels.swift:89-111](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinReconciliationModels.swift#L89)）、複数サーバー管理・特定ライブラリ選択・未DLストリーミング閲覧なし。 |
| **本棚** | **8.0 / 10** | 木目棚/グリッド/リスト、シリーズまとめ・巻数パース、「続きから読む」、発見タブ（著者/タイトル索引・おすすめ・ランダム）、色別しおり紐・履歴、Face IDロックと完成度が高い。一括操作・メタデータ編集・スマート棚/タグ絞り込み・読書統計が不足。 |
| **オフライン/同期** | **7.5 / 10** | SwiftData直列コアレッシング書込＋失敗時ロールバック再キュー＋読込失敗ReadOnly保護（`ShioriPersistenceWriter`）、HEIC端末解像度最適化圧縮＋無圧縮ZIP格納は秀逸。減点はiCloud/CloudKit同期なし、Jellyfin進捗プルなし、`URLSessionConfiguration.background` 未使用、オフライン時進捗送信失敗の永続リトライなし（`try?`で破棄）。 |
| **アクセシビリティ** | **4.0 / 10** | `PaginatedTextPageView` の本文 `accessibilityLabel` や 44pt ヒット領域は配慮あり。しかしアプリ全体で accessibility 修飾子が28箇所のみで、`accessibilityReduceMotion`・`@ScaledMetric`・`accessibilityAdjustableAction` は未使用。Dynamic Type 追従不足（固定サイズ多数）、漫画ページ・Booksフィルムストリップ・色選択ボタン等の VoiceOver 操作性が未整備。 |
| **コード品質** | **8.5 / 10** | 全ファイル400行未満のモジュール分割、`ShioriCore` 分離、細粒度 `@Observable` 最適化、純粋関数化と112件の単体テストは高水準。減点は未配線・デッドコードの残存（`importLocalEPUB`、`PageTransitionStyle.fade`、`onZoomStateChanged`、冊別設定3項目、`SpreadImageComposer`）。 |

---

### 3. コードの機能不具合 上位3件（リーダー中心）

#### 1. テキストEPUBの章内位置が永続化されず、最終章（および単一章EPUB）を開いた瞬間に「読了(100%)」＋Jellyfinへ完了誤送信される
- **箇所**:
  - [ReaderView.swift:58](../../Shiori/Views/Reader/ReaderView.swift#L58)（`textProgressStore` が画面ローカルの `@State` のみ）
  - [ReaderView+Actions.swift:36-41](../../Shiori/Views/Reader/ReaderView+Actions.swift#L36), [ReaderView+Actions.swift:222-231](../../Shiori/Views/Reader/ReaderView+Actions.swift#L222)
  - [PageCurlContainer+Navigation.swift:79-89](../../Shiori/Views/Reader/PageCurlContainer+Navigation.swift#L79)
  - [LibraryStore+ReadingProgress.swift:13-15](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+ReadingProgress.swift#L13)
- **条件**:
  1. 複数ページに分割されるテキスト章の途中でリーダーを閉じて再度開く。
  2. 単一XHTMLの小説EPUB（`pageCount == 1`）を開く、または複数章小説の最終章（`currentPage == pageCount - 1`）の1ページ目に遷移する。
- **影響**:
  - 章内ページめくりでは `currentSlotIndex` / `currentPage` が更新されず保存も走らないため、再オープン時に必ず章頭（0ページ目）へ戻される。HUDのページ数/進捗バーも章内移動中ずっと固定される。
  - `clampedPage >= totalPages - 1` のみで読了判定するため、最終章（単一章EPUBなら開いた瞬間）を1ページも読んでいない状態で `isCompleted = true` となり、「続きから読む」から消え、Jellyfin へ `PlayedItems` POST（読了）が即時送信される（[JellyfinClient+ProgressSync.swift:41-45](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinClient+ProgressSync.swift#L41)）。
- **修正**:
  - `MangaItem` / `ShioriSwiftDataEntities` / `BookReadingState` に章内進捗（例: `chapterProgress: Double?`）を追加し、`loadBook()` で `textProgressStore` に復元、`onTextPageTurned`（および `flushProgressSave`）で永続化する。
  - テキストスロットの読了条件を「最終スロット **かつ** 章内最終ページ到達（`subPageIndex >= layout.pageCount - 1`、Webtoonでは進捗 `>= 0.98`）」に変更する。
- **テスト**:
  - 単一章テキストEPUB（`pageCount == 1`, `subPageCount > 1`）を開いた直後に `isCompleted == false` であること、章内途中ページで保存→再オープン時に同一 `subPageIndex` へ復元されること、最終章の最終サブページ到達時のみ `isCompleted == true` になることを単体テストで検証。

#### 2. ズーム中に `UIPageViewController` のページめくりジェスチャが抑止されず、拡大パン操作がページめくりに奪われる
- **箇所**:
  - [PageCurlContainer.swift:42-43](../../Shiori/Views/Reader/PageCurlContainer.swift#L42)（`onZoomStateChanged` のコメントに「Use to suspend page-turn gestures」と明記）
  - [PageCurlContainer.swift:77-81](../../Shiori/Views/Reader/PageCurlContainer.swift#L77)（`UITapGestureRecognizer` のみ無効化）
  - [PageCurlContainer+Cache.swift:86-89](../../Shiori/Views/Reader/PageCurlContainer+Cache.swift#L86)
  - [ReaderView+Canvas.swift:32-66](../../Shiori/Views/Reader/ReaderView+Canvas.swift#L32)（`onZoomStateChanged` 未指定）
- **条件**:
  - ページ表示モード（特に iBunkoS / Books のデフォルト `transitionStyle == .curl`）で漫画ページをダブルタップまたはピンチ拡大（`zoomScale > 1.02`）し、左右へパン移動する。
- **影響**:
  - 下スワイプ終了だけは `canBeginSwipeDownDismiss` で抑止されている一方、`UIPageViewController` 自体のページめくり用 `UIPanGestureRecognizer`（`.pageCurl`）や内部スクロールビュー（`.scroll`）が一切無効化されないため、拡大中の横パンでページがめくれてしまい、`viewDidDisappear` でズームも強制リセットされる。
- **修正**:
  - `PageCurlContainer.Coordinator` に `setPageTurnGesturesEnabled(_ enabled: Bool)` を追加し、`controller.onZoomStateChanged` および `didFinishAnimating` でズーム状態に応じて切り替え（`.pageCurl` は `pvc.gestureRecognizers` のうち `dismissPanGesture`・無効化済み `UITapGestureRecognizer` 以外を `isEnabled = !zoomed`、`.scroll` は内部 `UIScrollView.isScrollEnabled = !zoomed`）。
- **テスト**:
  - `ReaderSlotViewController` のズーム状態変更（`zoomScale = 2.4` → `1.0`）を模擬し、`UIPageViewController` のページ送りジェスチャ／内部スクロールビューがズーム中に無効化され、等倍復帰およびページ遷移完了時に再有効化されること、`dismissPanGesture` を誤って破壊しないことを検証。

#### 3. 拡大ルーペ（`ルーペ`）がテキストEPUBおよび縦スクロール（Webtoon）モードで機能せず、操作を全遮断する透明オーバーレイになる
- **箇所**:
  - [ReaderHUDTopBar.swift:92-97](../../Shiori/Views/Reader/ReaderHUDTopBar.swift#L92), [ReaderHUDTopBar.swift:228-233](../../Shiori/Views/Reader/ReaderHUDTopBar.swift#L228), [ReaderHUDBottomBar.swift:34-39](../../Shiori/Views/Reader/ReaderHUDBottomBar.swift#L34)（全モードでルーペボタンを表示）
  - [ReaderView+Canvas.swift:71-86](../../Shiori/Views/Reader/ReaderView+Canvas.swift#L71)（全画面 `DragGesture(minimumDistance: 0)` で全タッチを吸収）
  - [ZoomableImageView+Pages.swift:10-15](../../Shiori/Views/Reader/ZoomableImageView+Pages.swift#L10)（テキストスロットは `scrollView.isHidden = true` かつ `textPageView` を `view` 直下に配置、`contentView.bounds == .zero`）
  - [ZoomableImageView+Gestures.swift:83-90](../../Shiori/Views/Reader/ZoomableImageView+Gestures.swift#L83)（`makeSnapshot()` が `contentView.bounds` のみ参照し `nil` を返す）
- **条件**:
  - テキストEPUBのページ表示中、または縦スクロール（Webtoon）モード表示中にHUDのルーペボタンを押して画面をドラッグする。
- **影響**:
  - テキストスロットでは `makeSnapshot()` が常に `nil`、Webtoon モードでは `PageCurlContainer` が破棄されており `controllerBox.controller?.snapshotCurrentSlot()` が常に `nil` となる。その結果、`LoupeOverlayView` は何も描画しないまま全画面オーバーレイがタップ・スクロールを完全遮断し、「終了」を押すまで操作不能に見える。
- **修正**:
  - テキストスロット対応：`makeSnapshot()` で `isTextSlot` の場合は `textPageView`（または `view`）を描画してスナップショットを返す。
  - Webtoon（およびルーペ非対応状態）：`isLoupeSupported` 条件（`settings.layoutMode == .paged` かつ必要なら画像スロットのみ）を導入し、非対応モードではHUDのルーペボタンを非表示/無効化し、レイアウト切替時に `loupeModeActive = false; loupe.end()` で自動解除する。
- **テスト**:
  - (1) `isTextSlot == true` の `ReaderSlotViewController` で `makeSnapshot()` が非nil画像を返すこと（またはテキスト時は非対応扱いならルーペ不可判定になること）、(2) `.paged` → `.webtoon` 切替時に `loupeModeActive` と `loupe.isActive` がリセットされることをテストで検証。

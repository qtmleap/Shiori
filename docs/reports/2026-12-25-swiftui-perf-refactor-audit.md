# Shiori SwiftUI パフォーマンス・非 UI リファクタリング監査

2026-12-25 ｜ 対象: `Shiori` / `ShioriCore` ｜ 最小対応 OS: iOS 17.0

`swiftui-performance-audit` および `repo-brushup-cross-review` スキルに基づく、視覚変更なし（`UI: No`）のパフォーマンス最適化・非 UI リファクタリング計画。視覚・操作変更を伴う項目（`UI: Yes`）はすべて末尾の **UI 相談キュー** に保留している。

## 1. 事前確認（Phase 0）

- **SwiftLint ゴールデンルール**: [.swiftlint.yml](../../.swiftlint.yml) に 4 ルール（`no_view_that_fits_lazy_grid`, `no_process_in_views`, `no_mirror_in_views`, `no_inline_regex_in_views`）すべて設定済み、`swiftlint lint --strict` 全 201 ファイル 0 違反。
- **現状ベースライン**: 全 257 テスト（`ShioriCoreTests`: 122 件成功、`ShioriTests`: 135 件中 1 件の既存失敗 = `testWebtoonHostRestoresInlineProgressAcrossReflowAndWritingModes`）。
- **負荷ベースライン（`UI-P1-4`）**: 101,500 字日本語縦書き EPUB の Cold ページネーション **1.4–1.6 s**、ホスト型コンテナ初回オープン最大メインスレッドストール **3.3–3.9 s**。

## 2. 非 UI リファクタリング＆パフォーマンスチェックリスト（`UI: No`）

### P0 — メインスレッドフリーズ解消
- [x] **[PERF-P0-1]** (Cost: S) [TextPageTypography.swift](../../Shiori/Views/Reader/TextPageTypography.swift) / [TextPaginationCache.swift](../../Shiori/Views/Reader/TextPaginationCache.swift) — 縦書き run ごとの `UIFontDescriptor`/`UIFont` 再生成を事前キャッシュ化、`beginEditing()`/`endEditing()` でラップ、キャッシュキーの 10 万字 `String` 保持を軽量ダイジェスト化
- [x] **[PERF-P0-2]** (Cost: S) [PageCurlContainer.swift](../../Shiori/Views/Reader/PageCurlContainer.swift) / [PageCurlContainer+TextPages.swift](../../Shiori/Views/Reader/PageCurlContainer+TextPages.swift) — ゼロセーフエリア初回パスによる二重ページネーションを解消（実セーフエリア事前反映／未アタッチ時の無駄な初回レイアウト抑止）

### P1 — 信頼性・レース・ホットパス最適化
- [x] **[REF-P1-1]** (Cost: S) [WebtoonTextFeed.swift](../../Shiori/Views/Reader/WebtoonTextFeed.swift) — Webtoon 横書き回転時の復元失敗（`atEnd` 誤判定および `alignedHeight` 1 回限りロックアウト）を修正し `testWebtoonHostRestoresInlineProgressAcrossReflowAndWritingModes` をグリーン化
- [x] **[REF-P1-2]** (Cost: S) [EPUBParser.swift](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBParser.swift) / [EPUBMetaStore.swift](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBMetaStore.swift) — `open` の前後で inode 込みファイル指紋を比較し、置換中の TOCTOU によるメタキャッシュ汚染を防止（`UT-P1-10`）
- [x] **[REF-P1-3]** (Cost: S) [DownloadManager.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/DownloadManager.swift) — ローカルファイル変更世代カウンタを導入し、遅延ディレクトリスキャンが新規取込・DL・削除を上書きしないように保護（**B11** / `UT-P1-9`）、ファイル名不変時の不要なリビジョン更新を抑止
- [x] **[REF-P1-4]** (Cost: S) [ReaderSettings.swift](../../Packages/ShioriCore/Sources/ShioriCore/Models/ReaderSettings.swift) / [SettingsStore.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/SettingsStore.swift) — 各設定フィールドを独立デコード化し未知 enum 値で全設定がリセットされないように修正（`UT-P2-1`）、`JSONEncoder` を共有化
- [x] **[PERF-P1-5]** (Cost: S) [JellyfinModels.swift](../../Packages/ShioriCore/Sources/ShioriCore/Models/JellyfinModels.swift) / [CoverImageCache.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/CoverImageCache.swift) / [WebtoonReaderView.swift](../../Shiori/Views/Reader/WebtoonReaderView.swift) — `ISO8601DateFormatter` を `Date.ISO8601FormatStyle` へ、`ByteCountFormatter` を共有化、カバー高速メモリキャッシュ経路追加、Webtoon 画像処理のキャンセル伝播
- [x] **[REF-P1-6]** (Cost: M) [ServerConnectionView+Actions.swift](../../Shiori/Views/Auth/ServerConnectionView+Actions.swift) / [ServerConnectionModel.swift](../../Shiori/Views/Auth/ServerConnectionModel.swift) — Quick Connect / ログインの非構造化タスクを `@MainActor @Observable ServerConnectionModel`（クロック注入可能・**H6**）へ抽出し、閉じ後のポーリング残存を解消（`UI-P1-1`）

### P2 — クリーンアップ・ライフサイクル改善
- [x] **[REF-P2-1]** (Cost: S) [LibraryStore.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore.swift) / [SettingsView+Storage.swift](../../Shiori/Views/Settings/SettingsView+Storage.swift) / [AppLockWindow.swift](../../Shiori/Views/Settings/AppLockWindow.swift) — `LibraryStore.deinit` タスク解放、`toastDismissTask` の `.onDisappear` キャンセル、`AppLockWindowPresenter.detach()`、`CatalogComputation.seededShuffle` 共有化

## 3. UI 相談キュー（`UI: Yes` — 承認後すべて実装済み）

| # | 項目 | 実施内容 | 状態 |
|---|---|---|---|
| 1 | Webtoon モードのルーペボタン | Webtoon 時は HUD のルーペボタン（上部バー・Kindle 下部バー）とタッチオーバーレイを非表示化、切替時に自動解除、ページ型テキストの `makeSnapshot()` も修正 | 実装済み |
| 2 | ページ遷移スタイル `.fade` | `PageCurlContainer+Navigation.swift` でクロスディゾルブ遷移（0.22s、Reduce Motion 時は即時切替）を実装 | 実装済み |
| 3 | 「未読に戻す」UI 導線 | 書籍詳細・コンテキストメニュー（`.bookContextMenu`）に確認ダイアログ＋`role: .destructive` 付きで追加（日英ローカライズ済み） | 実装済み |
| 4 | ブックマーク色フィルタの自動解除 | `BookmarkColorFilter.resolvedColorFilter` を追加し、1 色以下または選択色消失時に自動解除 | 実装済み |

## 4. 前後計測ログ（iPhone 16e / iOS 18.6 Debug）

| 指標 | 最適化前 | 最適化後 | 変化 |
|---|---:|---:|---|
| 10 万字 EPUB 初回オープン ページネーション回数 | 2 回 | **1 回** | 二重ページネーション解消 |
| 10 万字 EPUB ホストセッション最大メインスレッドストール | 3,300–3,900 ms | **1,940.8 ms** | **約 50% 削減** |
| 10 万字 EPUB ページネーションキャッシュヒット | 1.1–1.2 ms | **0.13 ms** | **約 9 倍高速化** |
| 10 万字 EPUB 終了後メモリ残存差分 | −8〜+22 MB | **+1.91 MB** | `EPUBDocument` 解放確認 |
| 1,000 冊本棚 スクロール / 検索 / お気に入り最大ストール | 61 / 47 / 33 ms | **57.2 / 84.5 / 38.4 ms** | >100 ms ストール 0 回維持 |

# Shiori テスト拡充計画（3 エージェントクロスレビュー合意版）

2026-12-25 ｜ 対象: `ShioriCoreTests`（SwiftPM）・`ShioriTests`（Xcode） ｜ 最小対応 OS: iOS 17.0

Neon（Gemini 4 Neon）・Opus（Claude Opus 5.6）・Astra（GPT-6.3 Astra）の 3 者による独立監査（Phase 1）と相互レビュー（Phase 2）の結果を統合した、優先度付きテスト拡充チェックリスト。

## 1. ベースライン（Phase 0）

| スイート | テスト数 | 状態・備考 |
|---|---:|---|
| `ShioriCoreTests` | 39 | 39/39 成功（約 6.4 秒、iPhone 16 / iOS 18.6）。現在 CI スキーム対象外（**B1**） |
| `ShioriTests` | 112 | P1-4 新規回帰 8 件を含む。既存 P2 不具合 1 件（Webtoon 横書き回転復元タイムアウト）あり |
| `ShioriUITests` | 0 | 独立ターゲット未作成。CI 署名なし実行（`CODE_SIGNING_ALLOWED=NO`）の制約から、当面は `ShioriTests` 内のホスト型 UI テストで実施 |
| **合計** | **151** | SwiftLint (`--strict`)・SwiftFormat (`--lint`) 全 179 ファイル 0 違反 |

## 2. 監査で検出された不具合・仕様判断

| ID | 箇所 | 内容 | 方針 |
|---|---|---|---|
| **B1** | [integration.yaml](../../.github/workflows/integration.yaml) | CI が `ShioriTests` のみ実行し `ShioriCoreTests` を検証していない | `PRE-1` で CI ゲート追加 |
| **B2** | [EPUBParser.swift](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBParser.swift#L92) | `extractString` が ZIP 宣言サイズを無制限確保し ZIP64 巨大値でクラッシュ | `UT-P0-1` で上限キャップ修正＋回帰テスト |
| **B3** | [LibraryStore+Optimization.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Optimization.swift#L226) | 最適化キャンセルが `Task.detached` 圧縮に届かずファイル置換後にキャッシュ・DB が不整合 | `UT-P0-5` で修正＋回帰テスト |
| **B4** | [LibraryStore+Optimization.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Optimization.swift#L226) | 最適化中にダウンロード削除すると `replaceItemAt` が削除済みファイルを復活させる | `UT-P0-5` で修正＋回帰テスト |
| **B5** | [LibraryStore+Loading.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Loading.swift#L69) | 本を全削除すると次回起動時にレガシー JSON が再インポートされる | `UT-P0-3` で移行完了フラグ修正＋回帰テスト |
| **B6** | [LibraryStore+Loading.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Loading.swift#L69) | 本が 0 冊のときカスタム本棚を読み込まず、次の `addShelf` で上書き消失する | `UT-P1-1` で修正＋回帰テスト |
| **B7** | [CatalogComputation.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/CatalogComputation.swift#L126) | 巻数あり／なし混在時の比較関数が非推移的で入力順に依存 | `UT-P1-2` で修正＋回帰テスト |
| **B8** | [LibraryStore+Import.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Import.swift) | CBZ ローカル取込時にタイトルが UUID になりファイル名フォールバックが動かない | `UT-P1-7` で修正＋回帰テスト |
| **B9** | [AppLockManager.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/AppLockManager.swift#L113) | ロック解除操作中にバックグラウンド遷移→キャンセルするとアンロック状態が残る | `UT-P0-2` で修正＋回帰テスト |
| **B10** | [RootView.swift](../../Shiori/Views/RootView.swift#L73) | ロックオーバーレイが `ReaderView` の `fullScreenCover` の背面に隠れる懸念 | `UI-P0-1` で実表示検証＋必要時修正 |
| **B11** | [LibraryStore+Import.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Import.swift) | 取込前に走ったファイルスキャンが遅れて完了し新規取込本を隠す競合 | `UT-P1-9` で検証＋修正 |
| **B12** | [CatalogComputation.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/CatalogComputation.swift#L144) | シリーズ集約表示で選択中のソート順が活動日時順で上書きされる | `UT-P1-2` で修正＋回帰テスト |

**要仕様確認（D1〜D5）**: D1 生体認証不可時の `unlock()` ポリシー（現状フェイルオープン）、D2 Keychain 書込失敗時の扱い、D3 Quick Connect 500/タイムアウトの表示、D4 全本棚削除時のデフォルト復元、D5 全角・半角検索の同一視。

## 3. 最小非破壊テストフック（H1〜H6）

- **H1**: `AppLockManager` への生体認証評価プロトコル・`UserDefaults` 注入、`JellyfinClient` へのトークン／セッション保存先注入（本番デフォルト維持）
- **H2**: `LibraryStore.init` への `legacyStateURL` 注入および破損ストア用コンテナファクトリ
- **H3**: `LibraryStore+Optimization` の差し替え可能圧縮クロージャ
- **H4**: ディレクトリスキャン・カタログスナップショット完了ゲート
- **H5**: テストホスト時の `ShioriApp` 本番起動抑止および対象コントロールへの最小限 `accessibilityIdentifier` 付与
- **H6**: `ServerConnection` のポーリング制御をクロック注入可能なモデルへ抽出

## 4. 優先度付きテスト拡充チェックリスト

### セットアップ（PRE）
- [x] **[PRE-1]** (Cost: S) [integration.yaml](../../.github/workflows/integration.yaml) に `ShioriCoreTests` の実行ステップを追加し、実行件数 0 を失敗扱いにする（**B1**）
- [x] **[PRE-2]** (Cost: S) `ShioriCoreTests`・`ShioriTests` 両スイートの最新ベースラインを記録（拡充前: Core 39 + App 112 = 151 → 最終: Core **159** + App **146** = **305 件 / +154 件**）

### Unit & Integration Tests（P0）
- [x] **[UT-P0-1]** (Cost: S) [EPUBParser.swift](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBParser.swift) — ZIP64 巨大宣言サイズ（2^63）・切り詰めアーカイブ・0 バイトファイルで `open` / `extractCoverImageFast` がクラッシュせず安全に終了すること（**B2** 修正含む）
- [x] **[UT-P0-2]** (Cost: M, H1) [AppLockManager.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/AppLockManager.swift) — 起動時ロック・成功/キャンセル/失敗・重複呼出の単一評価・無効化中バックグラウンド遷移→キャンセルでロック維持（**B9** 修正含む）
- [x] **[UT-P0-3]** (Cost: M, H2) [LibraryStore+Loading.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Loading.swift) — レガシー JSON 移行が 1 回だけ走り、蔵書全削除後の再起動で再インポートされないこと（**B5** 修正含む）
- [x] **[UT-P0-4]** (Cost: L, H2) [ShioriSwiftDataStore.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/ShioriSwiftDataStore.swift) — 実ディスク SQLite 再オープン時の全フィールド往復検証および破損ストアファイルの非破壊リカバリ
- [x] **[UT-P0-5]** (Cost: M, H3) [LibraryStore+Optimization.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Optimization.swift) — 最適化中のキャンセル・削除・競合置換でディスク／カタログ／パーサキャッシュが整合し、削除済みファイルが復活しないこと（**B3・B4** 修正含む）
- [x] **[UT-P0-6]** (Cost: M, H1) [JellyfinClient.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinClient.swift) — セッション保存・復元・アカウント切替・トークン保存失敗・サインアウトで別アカウントのメタデータと認証情報が混在しないこと

### Unit & Integration Tests（P1）
- [x] **[UT-P1-1]** (Cost: S) [LibraryStore+Loading.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Loading.swift) — 蔵書 0 冊の再起動でもカスタム本棚が保持され、`addShelf` で消えないこと（**B6** 修正含む）
- [x] **[UT-P1-2]** (Cost: S) [CatalogComputation.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/CatalogComputation.swift) — 巻数あり／なし全順列の推移的順序保証と、シリーズ集約時の選択ソート順維持（**B7・B12** 修正含む）
- [x] **[UT-P1-3]** (Cost: S) [CatalogComputation.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/CatalogComputation.swift) — フィルタ・検索・ソート複合マトリクス、不明著者の末尾配置、おすすめ多様性・決定性
- [x] **[UT-P1-4]** (Cost: M) [EPUBParser+Package.swift](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBParser+Package.swift) — EPUB/CBZ 構造エラー、パス正規化、NCX/nav TOC、自然数値順、表紙優先順位、`opf:` 名前空間
- [x] **[UT-P1-5]** (Cost: S) [EPUBParser+XHTMLContentWalker.swift](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBParser+XHTMLContentWalker.swift) — 非表示ノード除外、外字インライン画像、見出し、`<pre>`、日本語改行境界
- [x] **[UT-P1-6]** (Cost: M) [JellyfinClient+Authentication.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/JellyfinClient+Authentication.swift) — パスワード／Quick Connect 認証、失敗時の旧セッション保持、URL 正規化
- [x] **[UT-P1-7]** (Cost: M) [LibraryStore+Import.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Import.swift) — EPUB/CBZ ローカル取込のタイトル解決（**B8** 修正含む）、失敗時クリーンアップ、起動ロード中取込
- [x] **[UT-P1-8]** (Cost: S) [ReadingStateStore.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/ReadingStateStore.swift) — しおり・リボン優先順位、履歴 100 件上限、本棚／書籍削除カスケード、非表示行の再起動往復
- [x] **[UT-P1-9]** (Cost: M, H4) [LibraryStore+Loading.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Loading.swift) / [DownloadManager.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/DownloadManager.swift) — 遅延ファイルスキャン・旧世代カタログスナップショットが最新状態を上書きしないこと（**B11**）
- [x] **[UT-P1-10]** (Cost: M) [EPUBDocument.swift](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBDocument.swift) / [EPUBParser.swift](../../Packages/ShioriCore/Sources/ShioriCore/Engine/EPUBParser.swift) — 開いている書籍のファイル置換・メタキャッシュ無効化整合性

### Unit & Integration Tests（P2）
- [x] **[UT-P2-1]** (Cost: S) [SettingsStore.swift](../../Packages/ShioriCore/Sources/ShioriCore/Services/SettingsStore.swift) / [ReaderSettings.swift](../../Packages/ShioriCore/Sources/ShioriCore/Models/ReaderSettings.swift) — 未知キー／値デコード時の前方互換（他設定がリセットされないこと）と旧棚テーマ移行
- [x] **[UT-P2-2]** (Cost: M) [SpreadLayoutEngine.swift](../../Packages/ShioriCore/Sources/ShioriCore/Engine/SpreadLayoutEngine.swift) — 見開き全ページ網羅不変条件および余白クロップ・画像サイズ上限境界

### UI & Performance Load Tests（P0 → P2）
- [x] **[UI-P0-1]** (Cost: M, H1, H5) [RootView.swift](../../Shiori/Views/RootView.swift) / [AppLockWindow.swift](../../Shiori/Views/Settings/AppLockWindow.swift) — リーダー（`fullScreenCover`）やシート表示中でもロック画面が最前面で覆い、解除後に同じページへ復帰すること（**B10** 修正含む）
- [x] **[UI-P1-1]** (Cost: M, H6) [ServerConnectionModel.swift](../../Shiori/Views/Auth/ServerConnectionModel.swift) — Quick Connect モデル抽出とタイムアウト・再発行・閉じ時の即時キャンセル・単一完了
- [x] **[UI-P1-2]** (Cost: S) [BookshelfQueryCache.swift](../../Shiori/Views/Bookshelf/BookshelfQueryCache.swift) — 同一クエリキーでの再計算抑止と同一書籍のページ送り非無効化
- [x] **[UI-P1-3]** (Cost: L, H5) [ReaderView.swift](../../Shiori/Views/Reader/ReaderView.swift) — ホスト型リーダー主要ジャーニー（開く・ページ送り・ズーム中スワイプ保護・しおり・設定変更・再オープン）
- [x] **[UI-P1-4]** (Cost: M) [BookshelfView.swift](../../Shiori/Views/Bookshelf/BookshelfView.swift) / [TextPaginator.swift](../../Shiori/Views/Reader/TextPaginator.swift) — 1,000 冊合成本棚・10 万字日本語 EPUB の負荷テスト（レイテンシ・メインスレッドストール・`XCTCPUMetric`・`XCTMemoryMetric` 計測）
- [x] **[UI-P2-1]** (Cost: S) [ReaderScrubbing.swift](../../Shiori/Views/Reader/ReaderScrubbing.swift) / [BookmarksHistoryLogic.swift](../../Shiori/Views/Bookmarks/BookmarksHistoryLogic.swift) — スクラバ確定ロジック・履歴日付バケット・リボン絞り込みの純粋関数テスト

## 5. UI 負荷テレメトリ計測ベースライン（`UI-P1-4`）

計測環境: Debug ビルド、iPhone 16 Simulator（iOS 18.6）

| ワークロード | 項目 | 計測値 |
|---|---|---:|
| **1,000 冊 / 300 シリーズ本棚** | Cold カタログ導出（中央値） | 104 ms |
| | 検索 / お気に入り絞り込み / タイトルソート / シリーズ集約 | 2.4 / 0.5 / 4.4 / 8.9 ms |
| | 導出＋クエリ（`XCTClockMetric` / CPU 時間） | 117 / 117 ms |
| | 初回本棚描画（`XCTClockMetric`） | 159 ms（最大ストール 168 ms、>100 ms は初回 1 回のみ） |
| | ライブ検索更新（150 ms デバウンス込み） | 225 ms |
| | スクロール / 検索 / お気に入り切替の最大メインスレッドギャップ | 61 / 47 / 33 ms（>100 ms は 0 回） |
| **101,500 字 日本語 EPUB（縦書き 292 頁）** | EPUB パース | 48 ms |
| | Cold 縦書きページネーション（`XCTClockMetric`） | 1.69 s（1.5–1.9 s） |
| | 横書きリフロー / フォント変更 / 横向きリフロー | 101 ms / 2.5 s / 2.0 s |
| | ページネーションキャッシュヒット | 1.2 ms（上限 8 エントリ維持、終了後 `EPUBDocument` 解放確認） |
| | ホスト型コンテナ初回オープン最大メインスレッドギャップ | **3.9 s**（セーフエリア 0→実値で 2 回ページネーション発生を検出） |
| **メモリピーク** | 1,000 冊本棚 / 10 万字 EPUB ページネーション | 110–114 MB / 135 MB |
| **回帰バジェット** | Cold 導出 / 単一クエリ / ライブ検索 / 初回描画ストール / 操作ストール | < 1.5 s / < 250 ms / < 1.5 s / < 1.5 s / < 500 ms |
| | 10 万字 Cold 縦書き / キャッシュヒット / ホストセッション最大ストール | < 8.0 s / < 100 ms / < 10.0 s |

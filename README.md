<img src="assets/icon.svg" width="64" height="64" alt="">

# Shiori

Jellyfin 対応の iOS / iPadOS ネイティブ漫画ビューワー（SwiftUI）。  
コア分離構成（`Packages/ShioriCore`）を採用し、**MIT ライセンスの定番 Swift ライブラリ**を活用して車輪の再発明を避けています。

## アーキテクチャ & 利用しているライブラリ

`Packages/ShioriCore`（ローカル Swift Package）にドメイン・通信・EPUB エンジンを集約し、`Shiori` アプリターゲットは UI 層に専念しています。サードパーティの依存はすべて **MIT ライセンス**で、ほかに自社（`qtmleap`）製パッケージを利用しています（詳細: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)）。

- **[ZIPFoundation](https://github.com/weichsel/ZIPFoundation)** (MIT) — EPUB / ZIP / CBZ のストリーミング展開・アーカイブ生成
- **[SwiftSoup](https://github.com/scinfu/SwiftSoup)** (MIT) — `container.xml` / `package.opf` / `nav.xhtml` / `toc.ncx` / XHTML 内画像の XML・HTML DOM 解析
- **[Alamofire](https://github.com/Alamofire/Alamofire)** (MIT) — Jellyfin REST API & クイックコネクトの HTTP 通信（型付き `RequestType`）
- **[Nuke](https://github.com/kean/Nuke)** (MIT) — 表紙画像の非同期取得・メモリ＆ディスクキャッシュ
- **[LicenseList](https://github.com/cybozu/LicenseList)** (MIT) — アプリ内のライセンス一覧画面
- **[JellyfinSDK](https://github.com/qtmleap/JellyfinSDK)** (`qtmleap`) — Jellyfin のサインイン処理とサインイン画面
- **QuantumLeap** (`qtmleap`、非公開リポジトリ) — Keychain ラッパー（Jellyfin アクセストークンの保存）、設定画面の共通 UI、アップデート通知。ビルドには `qtmleap/QuantumLeap` の読み取り権限が必要です

## 主な機能

- **Jellyfin 連携 & クイックコネクト**: Quick Connect 6桁コード承認、パスワードログイン、オンデマンドダウンロード、読書進捗・お気に入り同期、SwiftData によるリモート情報のローカル永続化
- **ローカルファイルの取り込み**: ファイルアプリから EPUB / CBZ / ZIP / PDF を複数選択してインポート。ファイルアプリなどの「このアプリで開く」（Open In）からも直接追加
- **PDF 対応**: PDF の漫画・書籍も本棚に並べ、EPUB と同じリーダーで表示
- **バックグラウンドダウンロード & マルチアカウント**: アプリ終了後も継続するダウンロード、サーバー・ユーザーごとに分離されたライブラリ
- **木目本棚 & グループ表示**: ウォールナット／メープル／システムテーマ、本棚／グリッド／リスト表示、シリーズ別・作者別・ジャンル別・発行年別の横スワイプ棚、カスタム本棚、続きから読む
- **3 つのリーダー操作モード**: **クラシック / ミニマル / モダン** を 1 タップ切替（タップ領域・ページめくり・読書中フッターをモードごとに最適化）
- **高機能漫画リーダー**: 見開き表示（自動／単ページ／見開き固定）、表紙単独表示、見開きズレ補正、横長見開き自動判定、右開き／左開き、ページカール／スライド／フェード、縦スクロール（Webtoon）、拡大ルーペ、余白カット、画質・色調補正
- **小説の縦書き & ルビ表示**: リフロー型 EPUB の縦書き／横書き、`<ruby>` のふりがな、書体・文字サイズ・行間・余白の調整
- **本文検索 & 辞書**: リフロー型 EPUB の本文を検索して該当箇所へ移動、長押しした語句を内蔵辞書で調べる
- **iPhone / iPad の横向き対応**: 画面幅に合わせた本棚の列数と見開き表示
- **次の巻へ**: 最終ページから同じシリーズの次巻をそのまま開く
- **複数しおり & 読書履歴**: 5 色のしおり紐＋メモ付き複数しおり、日付別読書履歴
- **プライバシーロック**: Face ID / Touch ID / デバイスのパスコードによるアプリロック、アプリ切替時プライバシーぼかし

## ビルド・テスト方法

`Shiori.xcodeproj` を Xcode で開くか、CLI からビルド・テストできます。シミュレータ名は手元にあるもの（`xcrun simctl list devices available`）に置き換えてください。

```bash
# アプリのビルド + ShioriTests（UI ジャーニー・性能テストを含む全件）
xcodebuild test -project Shiori.xcodeproj -scheme Shiori \
  -destination 'platform=iOS Simulator,name=iPhone 17'

# ShioriCore のユニットテスト（iOS 専用のため `swift test` は使えません）
(cd Packages/ShioriCore && xcodebuild test -scheme ShioriCore \
  -destination 'platform=iOS Simulator,name=iPhone 17')
```

PR の CI（`Unit Tests`）は `ShioriCore` のテストと、アプリのビルド + `ShioriTests` の高速なユニットテストを実行します。`AppLockUITests` / `ReaderJourneyUITests` / `PerformanceLoadTests` / `PerformanceTextLoadTests` は時間がかかるため除外しているので、手元で実行してください。

## TestFlight リリース & CI/CD

GitHub Actions ワークフローを用意しています（[integration.yaml](.github/workflows/integration.yaml) / [deployment.yaml](.github/workflows/deployment.yaml)）。  
デフォルトで Bundle ID `jp.qleap.shiori`・Team ID `5Q94QJ7G98`・バージョン `1.0.0` が設定済みです。GitHub Environment `testflight`（**Settings → Environments**）に以下を登録し、`v1.0.0` などのタグを push すると TestFlight へ自動アーカイブ＆アップロードされます。

| Secret 名 | 内容 |
|---|---|
| `TESTFLIGHT_ASC_KEY_ID` | App Store Connect API Key ID |
| `TESTFLIGHT_ASC_ISSUER_ID` | App Store Connect Issuer ID |
| `TESTFLIGHT_ASC_KEY_CONTENT` | `.p8` 秘密鍵の内容（そのまま、または Base64） |
| `TESTFLIGHT_MATCH_PASSWORD` | `match` 証明書リポジトリの暗号化パスフレーズ |
| `TESTFLIGHT_MATCH_APP_CLIENT_ID` / `TESTFLIGHT_MATCH_APP_PRIVATE_KEY` | `qtmleap/match` と `qtmleap/QuantumLeap` を読み取る GitHub App |
| `MATCH_GIT_TOKEN` / `QUANTUMLEAP_READ_TOKEN`（代替） | GitHub App を使わない場合の読み取り用トークン |

`workflow_dispatch` では Fastlane の lane を選択できます。

| lane | 動作 |
|---|---|
| `beta` | アーカイブして TestFlight へアップロード |
| `verify` | 署名とアーカイブのみ検証（アップロードしない） |
| `setup_app` | Bundle ID とアプリ記録の確認 |
| `sync_certs` | 証明書・プロファイルの取得 |
| `builds` | TestFlight のビルド一覧を表示 |

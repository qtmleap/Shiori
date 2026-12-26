<img src="assets/icon.svg" width="64" height="64" alt="">

# Shiori

Jellyfin 対応の iOS / iPadOS ネイティブ漫画ビューワー（SwiftUI）。  
コア分離構成（`Packages/ShioriCore`）を採用し、**MIT ライセンスの定番 Swift ライブラリ**を活用して車輪の再発明を避けています。

## アーキテクチャ & 利用している MIT ライブラリ

`Packages/ShioriCore`（ローカル Swift Package）にドメイン・通信・EPUB エンジンを集約し、`Shiori` アプリターゲットは UI 層に専念しています。すべての外部依存は **MIT ライセンス**です（詳細: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)）。

- **[ZIPFoundation](https://github.com/weichsel/ZIPFoundation)** (MIT) — EPUB / ZIP / CBZ のストリーミング展開・アーカイブ生成
- **[SwiftSoup](https://github.com/scinfu/SwiftSoup)** (MIT) — `container.xml` / `package.opf` / `nav.xhtml` / `toc.ncx` / XHTML 内画像の XML・HTML DOM 解析
- **[Alamofire](https://github.com/Alamofire/Alamofire)** (MIT) — Jellyfin REST API & クイックコネクトの HTTP 通信（型付き `RequestType`）
- **[Nuke](https://github.com/kean/Nuke)** (MIT) — 表紙画像の非同期取得・メモリ＆ディスクキャッシュ
- **[KeychainAccess](https://github.com/kishikawakatsumi/KeychainAccess)** (MIT) — Jellyfin アクセストークンの Keychain 保存

## 主な機能

- **Jellyfin 連携 & クイックコネクト**: Quick Connect 6桁コード承認、パスワードログイン、オンデマンドダウンロード、読書進捗・お気に入り同期、SwiftData によるリモート情報のローカル永続化
- **ローカルファイルの取り込み**: ファイルアプリから EPUB / CBZ / ZIP を複数選択してインポート
- **バックグラウンドダウンロード & マルチアカウント**: アプリ終了後も継続するダウンロード、サーバー・ユーザーごとに分離されたライブラリ
- **木目本棚 & グループ表示**: ウォールナット／メープル／システムテーマ、本棚／グリッド／リスト表示、シリーズ別・作者別・ジャンル別・発行年別の横スワイプ棚、カスタム本棚、続きから読む
- **3 つのリーダー操作モード**: **クラシック / ミニマル / モダン** を 1 タップ切替（タップ領域・ページめくり・読書中フッターをモードごとに最適化）
- **高機能漫画リーダー**: 見開き表示（自動／単ページ／見開き固定）、表紙単独表示、見開きズレ補正、横長見開き自動判定、右開き／左開き、ページカール／スライド／フェード、縦スクロール（Webtoon）、拡大ルーペ、余白カット、画質・色調補正
- **小説の縦書き & ルビ表示**: リフロー型 EPUB の縦書き／横書き、`<ruby>` のふりがな
- **iPhone / iPad の横向き対応**: 画面幅に合わせた本棚の列数と見開き表示
- **次の巻へ**: 最終ページから同じシリーズの次巻をそのまま開く
- **複数しおり & 読書履歴**: 5 色のしおり紐＋メモ付き複数しおり、日付別読書履歴
- **プライバシーロック**: Face ID / Touch ID / デバイスのパスコードによるアプリロック、アプリ切替時プライバシーぼかし

## ビルド・テスト方法

`Shiori.xcodeproj` を Xcode で開くか、CLI からビルド・テストできます。

```bash
xcodebuild -project Shiori.xcodeproj -scheme Shiori -destination 'platform=iOS Simulator,name=iPhone 16' test
```

## TestFlight リリース & CI/CD

GitHub Actions ワークフローを用意しています（[integration.yaml](.github/workflows/integration.yaml) / [deployment.yaml](.github/workflows/deployment.yaml)）。  
デフォルトで Bundle ID `jp.qleap.shiori`・Team ID `5Q94QJ7G98`・バージョン `0.0.1` が設定済みです。GitHub Environment `testflight`（**Settings → Environments**）に以下を登録し、`v0.0.1` などのタグを push すると TestFlight へ自動アーカイブ＆アップロードされます。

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

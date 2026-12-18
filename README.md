<img src="assets/icon.svg" width="64" height="64" alt="">

# Shiori

Jellyfin 対応の iOS / iPadOS ネイティブ漫画ビューワー（SwiftUI）。  
**KotatsuCore** のようなコア分離構成（`Packages/ShioriCore`）を採用し、**MIT ライセンスの定番 Swift ライブラリ**を活用して車輪の再発明を避けつつ、**Musicfin**・**Kotatsu**・**iBunkoHD / iBunkoS** の使いやすさを融合しています。

## アーキテクチャ & 利用している MIT ライブラリ

`Packages/ShioriCore`（ローカル Swift Package）にドメイン・通信・EPUB エンジンを集約し、`Shiori` アプリターゲットは UI 層に専念しています。すべての外部依存は **MIT ライセンス**です（詳細: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)）。

- **[ZIPFoundation](https://github.com/weichsel/ZIPFoundation)** (MIT) — EPUB / ZIP / CBZ のストリーミング展開・アーカイブ生成
- **[SwiftSoup](https://github.com/scinfu/SwiftSoup)** (MIT) — `container.xml` / `package.opf` / `nav.xhtml` / `toc.ncx` / XHTML 内画像の XML・HTML DOM 解析
- **[Get](https://github.com/kean/Get)** (MIT) — Jellyfin REST API & クイックコネクト用 `APIClient`
- **[Nuke](https://github.com/kean/Nuke)** (MIT) — 表紙画像の非同期取得・メモリ＆ディスクキャッシュ
- **[KeychainAccess](https://github.com/kishikawakatsumi/KeychainAccess)** (MIT) — Jellyfin アクセストークン＆4桁パスコードの Keychain 保存

## 主な機能

- **Jellyfin 連携 & クイックコネクト**: Quick Connect 6桁コード承認、パスワードログイン、オンデマンドダウンロード、読書進捗・お気に入り同期、SwiftData によるリモート情報のローカル永続化
- **木目本棚 & Apple Books 風グループ表示**: ウォールナット／メープル／システムテーマ、本棚／グリッド／リスト表示、シリーズ別・作者別・ジャンル別・発行年別の横スワイプ棚、カスタム本棚、続きから読む
- **3 つのリーダー操作モード**: **iBunkoS / Kindle / Books** モードを 1 タップ切替（タップ領域・ページめくり・読書中フッターを各アプリ流に最適化）
- **高機能漫画リーダー**: 見開き表示（自動／単ページ／見開き固定）、表紙単独表示、見開きズレ補正、横長見開き自動判定、右開き／左開き、ページカール／スライド／フェード、縦スクロール（Webtoon）、拡大ルーペ、余白カット、画質・色調補正
- **複数しおり & 読書履歴**: 5 色のしおり紐＋メモ付き複数しおり、日付別読書履歴
- **プライバシーロック**: 4 桁パスコード + Face ID / Touch ID ロック、アプリ切替時プライバシーぼかし

## ビルド・テスト方法

`Shiori.xcodeproj` を Xcode で開くか、CLI からビルド・テストできます。

```bash
xcodebuild -project Shiori.xcodeproj -scheme Shiori -destination 'platform=iOS Simulator,name=iPhone 16' test
```

## TestFlight リリース & CI/CD

GitHub Actions ワークフローを用意しています（[integration.yaml](.github/workflows/integration.yaml) / [deployment.yaml](.github/workflows/deployment.yaml)）。  
デフォルトで Bundle ID `jp.qleap.shiori`・Team ID `5Q94QJ7G98`・バージョン `0.0.1` が設定済みです。リポジトリの **Settings → Secrets and variables → Actions** に以下を登録し、`v0.0.1` などのタグを push（または `workflow_dispatch` を実行）すると TestFlight へ自動アーカイブ＆アップロードされます。

| Secret 名 | 内容 |
|---|---|
| `ASC_KEY_ID` | App Store Connect API Key ID |
| `ASC_ISSUER_ID` | App Store Connect Issuer ID |
| `ASC_KEY_P8_BASE64` | `.p8` 秘密鍵を Base64 エンコードした文字列 |
| `QUANTUMLEAP_READ_TOKEN` | プライベートパッケージ `qtmleap/QuantumLeap` 読み取り用トークン |
| `APPLE_TEAM_ID`（任意） | 既定値 `5Q94QJ7G98` を上書きする場合のみ |
| `APP_BUNDLE_ID`（任意） | 既定値 `jp.qleap.shiori` を上書きする場合のみ |

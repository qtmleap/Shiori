fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## iOS

### ios setup_app

```sh
[bundle exec] fastlane ios setup_app
```

App Store Connect に Bundle ID を作成し、アプリ記録の存在を確認する

### ios builds

```sh
[bundle exec] fastlane ios builds
```

TestFlight に届いているビルド一覧を表示する

### ios sync_certs

```sh
[bundle exec] fastlane ios sync_certs
```

match で App Store 向け証明書・プロファイルを取得（MATCH_ALLOW_CREATE=1 で新規作成）

### ios beta

```sh
[bundle exec] fastlane ios beta
```

アーカイブして TestFlight（内部テスター向け）へ配信する

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).

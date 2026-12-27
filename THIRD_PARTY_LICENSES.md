# Third-Party Licenses

All third-party Swift packages resolved for Shiori are **MIT-licensed**. The remaining packages are first-party (`qtmleap`). Versions are pinned in the two `Package.resolved` files (app project and `Packages/ShioriCore`).

## Direct dependencies

| Package | Repository | License | Usage |
| :--- | :--- | :--- | :--- |
| **ZIPFoundation** | https://github.com/weichsel/ZIPFoundation | MIT | Streaming EPUB / ZIP / CBZ extraction & EPUB creation |
| **SwiftSoup** | https://github.com/scinfu/SwiftSoup | MIT | EPUB `container.xml`, `package.opf`, `toc.ncx`, `nav.xhtml`, and XHTML image/text DOM parsing |
| **Alamofire** | https://github.com/Alamofire/Alamofire | MIT | HTTP transport of the Jellyfin REST & Quick Connect APIs (typed `RequestType` endpoints) and of the sign-in requests |
| **Nuke** | https://github.com/kean/Nuke | MIT | Book cover downloading, decoding, memory cache, and disk `DataCache` |
| **LicenseList** | https://github.com/cybozu/LicenseList | MIT | In-app license list |
| **JellyfinSDK** (`JellyfinSDK`, `JellyfinSDKUI`) | https://github.com/qtmleap/JellyfinSDK | First-party (`qtmleap`) | Jellyfin sign-in requests, server address rules, Keychain store & sign-in screens |
| **QuantumLeap** (`QuantumLeap`, `QuantumLeapUpdates`, `QuantumLeapKeychain`) | https://github.com/qtmleap/QuantumLeap (private) | MIT, first-party (`qtmleap`) | Shared settings UI, app update prompt, and the Keychain wrapper used by JellyfinSDK |

## Transitive dependencies

| Package | Repository | License | Pulled in by |
| :--- | :--- | :--- | :--- |
| **KeychainAccess** | https://github.com/kishikawakatsumi/KeychainAccess | MIT | `QuantumLeapKeychain` (Jellyfin access tokens in the iOS Keychain) |
| **BetterSafariView** | https://github.com/stleamist/BetterSafariView | MIT | `QuantumLeap` |
| **SwiftUI Introspect** | https://github.com/siteline/swiftui-introspect | MIT | `QuantumLeap` |
| **SwiftyBeaver** | https://github.com/SwiftyBeaver/SwiftyBeaver | MIT | `QuantumLeap` |
| **Siren** | https://github.com/ArtSabintsev/Siren | MIT | `QuantumLeapUpdates` |
| **swift-clocks** | https://github.com/pointfreeco/swift-clocks | MIT | `QuantumLeapUpdates` |
| **swift-concurrency-extras** | https://github.com/pointfreeco/swift-concurrency-extras | MIT | `swift-clocks` |
| **swift-issue-reporting** (formerly `xctest-dynamic-overlay`) | https://github.com/pointfreeco/swift-issue-reporting | MIT | `swift-clocks`, `swift-concurrency-extras` |

> Note: The official `jellyfin-sdk-swift` is licensed under MPL-2.0, so `ShioriCore` builds its Jellyfin REST client directly on `Alamofire` (MIT) to keep all third-party code dependencies strictly MIT-licensed.

## Branding Assets

- **Jellyfin Official SVG Logo** (`icon-transparent.svg`) from [jellyfin/jellyfin-ux](https://github.com/jellyfin/jellyfin-ux), licensed under [CC-BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).


# Third-Party Licenses

`ShioriCore` uses only **MIT-licensed** third-party Swift packages to avoid reinventing low-level infrastructure:

| Package | Repository | License | Usage in ShioriCore |
| :--- | :--- | :--- | :--- |
| **ZIPFoundation** | https://github.com/weichsel/ZIPFoundation | MIT | Streaming EPUB / ZIP / CBZ extraction & EPUB creation |
| **SwiftSoup** | https://github.com/scinfu/SwiftSoup | MIT | EPUB `container.xml`, `package.opf`, `toc.ncx`, `nav.xhtml`, and XHTML image/text DOM parsing |
| **KeychainAccess** (via JellyfinSDK) | https://github.com/kishikawakatsumi/KeychainAccess | MIT | Secure iOS Keychain storage for Jellyfin access tokens & 4-digit passcode |
| **JellyfinSDK** | https://github.com/qtmleap/JellyfinSDK | First-party (`qtmleap`) | Jellyfin sign-in requests, server address rules, Keychain store & sign-in screens |
| **Alamofire** (via JellyfinSDK) | https://github.com/Alamofire/Alamofire | MIT | HTTP transport of the sign-in requests |
| **QuantumLeap** (`QuantumLeapKeychain`, via JellyfinSDK) | https://github.com/qtmleap/QuantumLeap | First-party (`qtmleap`) | Keychain wrapper |
| **Nuke** | https://github.com/kean/Nuke | MIT | Book cover downloading, decoding, memory cache, and disk `DataCache` |
| **Get** | https://github.com/kean/Get | MIT | Declarative async/await HTTP `APIClient` & `Request<T>` for Jellyfin REST & Quick Connect APIs |

> Note: The official `jellyfin-sdk-swift` is licensed under MPL-2.0, so `ShioriCore` builds its Jellyfin REST client directly on `kean/Get` (MIT)—the same underlying HTTP client used by `jellyfin-sdk-swift`—to keep all third-party code dependencies strictly MIT-licensed.

## Branding Assets

- **Jellyfin Official SVG Logos** (`icon-transparent.svg`, `banner-light.svg`, `banner-dark.svg`) from [jellyfin/jellyfin-ux](https://github.com/jellyfin/jellyfin-ux), licensed under [CC-BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).


# Shiori 3-Agent Repository Cross-Review — Final Report (`9e81b3c`)

- **Date**: 2026-12-26
- **Repository**: `qtmleap/Shiori` (iOS 17.0+ Universal iPhone/iPad)
- **Base Commit**: `9e81b3c`
- **Verified Quality Baseline**:
  - `ShioriCoreTests`: **325 / 325 passing (0 failures)** on iPhone 16e (iOS 18.6 Simulator)
  - `ShioriTests`: **193 / 193 passing (0 failures)** on iPhone 16e (iOS 18.6 Simulator)
  - **Total**: **518 / 518 passing (0 failures)**
  - `swiftlint lint --strict`: **0 violations** (all 281 Swift files ≤ 400 lines, all 4 golden SwiftUI rules active)
  - `swiftformat --lint .`: **0 diffs**
  - `plutil -lint`: `Shiori/Info.plist` and `Shiori/PrivacyInfo.xcprivacy` OK
- **Visual Capture**: iPhone 16e (iOS 18.6) — 7 real-data screens from a 780-title / 297-author Jellyfin library (`Bookshelf`, `Series Detail`, `Live Manga Reader`, `Reader HUD`, `Discover`, `Bookmarks`, `Settings Light`). iPad Portrait/Landscape evaluated via static code read.
- **Competitors**: Glassy Comics, YACReader, Panels, i文庫HD
- **Prior Baseline**: [2026-12-25-shiori-cross-review-v2.md](2026-12-25-shiori-cross-review-v2.md) (`c68eab4` + working tree, Consensus `61.8 / 100`, 2 P0 + 9 P1 + 4 P2)

---

## Executive Summary & Progress Verdict: **Improved (`61.8 → 78.0 / 100`, `+16.2`)**

**Unanimous 3-Agent Code Verdict: GO / APPROVE — `0 P0`, `0 Code P1`.**

All P0, P1, and P2 findings from the prior cross-review (`c68eab4`), plus all 7 Round 1 P1s discovered at `ae0b50f` and all 4 edge-case P1s discovered by Astra at `1278e55`, have been resolved and verified by 518 passing tests and 3-agent re-review.

### Prior Findings Resolution (`c68eab4` → `ae0b50f` → `1278e55` → `9e81b3c`)

| Cycle / Finding | Status | Evidence |
|---|---|---|
| `v2 P0-1` Unconfirmed deletion (books, downloads, bookmarks, samples) | **Resolved** | Confirmed `.confirmationDialog` + `role: .destructive` across all paths; `.jellyfin` eviction separated from `.local` removal; annotated samples preserved |
| `v2 P0-2` Uncommitted tree & CI guards | **Resolved** | Committed cleanly (`ae0b50f` → `1278e55` → `9e81b3c`); nonzero-test guards on both `ShioriCoreTests` & `ShioriTests` in `.github/workflows/integration.yaml` |
| `v2 P1-1..P1-9` Local import, unified opener + toast, multi-account isolation, HTTPS + header cover auth, App Lock fail-closed, accessibility, neutral presets, iPhone landscape + `<ruby>` + off-main pagination | **Resolved** | 100k-char vertical EPUB stall reduced `3,900 ms → ~60 ms`; dark-theme ruby & non-ruby color emoji pixel-tested; 5-entity & 6-entity SwiftData migrations verified on iOS 18.6 |
| `v3 P1-A` Optimization rewriting `.local`/`.sample` originals | **Resolved** | `Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Optimization.swift` restricted to `.jellyfin` with pre-replace validation & `failedCount`/`unchangedCount` |
| `v3 P1-B` Unsupported Jellyfin formats downloaded before failing | **Resolved** | `MangaItem+FileFormat.swift` + gating in `BookOpener.swift`, `BookDetailSheet.swift`, `BookBadgesAndMenus.swift`, `SeriesDetailView.swift` |
| `v3 P1-C / v4 P1-2` Silent sync failures, 401/403 separation, misleading partial-sync success | **Resolved** | `.partialSyncFailure(failedOutboundCount:message:)`, HTTP 401 vs 403 separation, `LibraryFeedback.swift`, `PartialSyncFailureTests.swift` |
| `v3 P1-D / v4 P1-4` Persistence write failures & reader visibility | **Resolved** | `LibraryStore+WriteFailures.swift`, import commit barrier, `ReaderView` toast overlay + re-surface on dismissal (`RootView.swift`) |
| `v3 P1-E` `.jellyfin` downloads included in iCloud backup | **Resolved** | `isExcludedFromBackup = true` on install, optimization, and launch migration (preserving `.local` backups) |
| `v3 P1-F / v4 P1-5` Queued/staged/interrupted download recovery | **Resolved** | `DownloadTransferLedger` persists queued/staged records; token-named staged files recover `.transferring` crashes (`DownloadManager+Relaunch.swift`, `InterruptedTransferTests.swift`) |
| `v4 P1-3` Abandoned password / Quick Connect login committing `saveSession` | **Resolved** | Separated `authenticate(...)` from `installSession(_:)` (`JellyfinClient+Authentication.swift`, `ServerConnectionModel.swift`, `ShioriTests+ServerConnection.swift`) |
| `v3 P1-G` Privacy policy route & external policy content | **Code Resolved / External Pending** | App links to live `https://qleap.jp/term/privacy_policy/`; external website text still needs a Shiori section before App Store submission |

---

## 3-Agent 100-Point Scorecard (10 Axes × 10 Points)

| Axis | Lead Neon | Opus (`1278e55`) | Astra (`9e81b3c`) | Consensus | Δ vs. v2 (`61.8`) |
|---|---:|---:|---:|---:|---:|
| 1. Core Functionality & Completeness | 8.5 | 8.0 | 8.5 | **8.3 / 10** | `+2.3` |
| 2. Differentiation & Competitive Moat | 8.0 | 7.0 | 7.0 | **7.3 / 10** | `+0.6` |
| 3. UX, Visual Polish & HIG | 7.5 | 7.5 | 7.5 | **7.5 / 10** | `+1.5` |
| 4. Onboarding & Usability | 8.0 | 7.5 | 7.5 | **7.7 / 10** | `+2.9` |
| 5. Monetization & Market Readiness | 6.0 | 5.0 | 6.0 | **5.7 / 10** | `+1.7` |
| **Product Subtotal** | **38.0** | **35.0** | **36.5** | **36.5 / 50** | **`+9.0`** |
| 6. Architecture & Modularity | 8.5 | 8.0 | 8.5 | **8.3 / 10** | `+0.5` |
| 7. Code Quality & Maintainability | 8.5 | 8.5 | 8.0 | **8.3 / 10** | `+0.3` |
| 8. Performance & Resource Efficiency | 8.0 | 8.0 | 7.5 | **7.8 / 10** | `+1.1` |
| 9. Security, Privacy & Data Integrity | 8.5 | 8.5 | 9.0 | **8.7 / 10** | `+3.5` |
| 10. Testing, CI/CD & Release Readiness | 8.5 | 7.5 | 9.0 | **8.3 / 10** | `+1.6` |
| **Engineering Subtotal** | **42.0** | **40.5** | **42.0** | **41.5 / 50** | **`+7.2`** |
| **TOTAL** | **80.0** | **75.5** | **78.5** | **78.0 / 100** | **`+16.2`** |

---

## Remaining Items (0 Code P0, 0 Code P1)

### External Release Prerequisites (Outside Repository)
1. **Privacy Policy Website Content**: Add a Shiori-specific section (covering Jellyfin credentials, local storage, network transfers, deletion) to `https://qleap.jp/term/privacy_policy/` before App Store submission.
2. **Remote Push & GitHub `testflight` Environment**: Push `main` to run remote `Integration` CI, and provision the `testflight` GitHub environment + ASC/match secrets if using TestFlight CD.

### Non-Blocking P2 Backlog
- Deduplicate the extra public-info probe during password login (`ServerConnectionModel.swift:140` / `JellyfinClient+Authentication.swift:101`).
- Move `DownloadManager+Relaunch.swift` directory enumeration & ledger writes off `@MainActor` for very large interrupted batches.
- Investigate Maple inactive tab-bar contrast override by `.toolbarBackground(..., for: .tabBar)`.
- Long-term competitive roadmap: PDFKit / CBR support, in-book novel search & text selection, iCloud annotation sync, StoreKit monetization.

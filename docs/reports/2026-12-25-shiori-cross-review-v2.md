# Shiori 3-Agent Repository Cross-Review Snapshot

- **Date**: 2026-12-25
- **Repository**: `qtmleap/Shiori` (iOS 17.0+ Universal iPhone/iPad)
- **Base Commit**: `c68eab4` + current working tree (211 Swift files: 160 source, 51 test; 317 passing tests: 159 `ShioriCoreTests` + 158 `ShioriTests`; SwiftLint `--strict` 0 violations)
- **Visual Capture**: iPhone 16e (iOS 18.6) — 9 real-data screens from a 780-title / 297-author Jellyfin library (`Bookshelf`, `Series Detail`, `Live Manga Reader`, `Reader HUD`, `Reader Settings`, `Discover`, `Bookmarks`, `Settings Light/Dark`). iPad Portrait/Landscape evaluated via static read (host simulator contention).
- **Competitors**: Glassy Comics, YACReader, Panels, i文庫HD
- **Prior Baseline**: `docs/reports/2026-12-25-shiori-cross-review.md` (old 8-axis rubric: Function 6.2/10, Code 7.8/10, Overall 6.4/10)

## Progress Verdict vs. Prior Baseline: **Improved**
- **Prior Findings Resolution**: **6 Resolved**, **2 Partially Resolved**, **1 Unresolved**, **0 Regressions**
  - `P1-1` Jellyfin progress reset / inbound sync: **Resolved**
  - `P1-2` Offline favorite overwrite: **Resolved**
  - `P1-3` Unreadable download installation: **Resolved**
  - `P1-4` Chapter resume & completion logic: **Resolved**
  - `P2` Webtoon horizontal rotation restore: **Resolved**
  - `P2` Series sort order override: **Resolved**
  - `P2` `.fade` transition & iPhone portrait lock: **Partially Resolved** (`.fade` cross-dissolve implemented; iPhone still portrait-only)
  - `P2` Ruby (`<rt>`/`<rp>`) rendering: **Unresolved**
  - `P2` Core tests in CI: **Partially Resolved** (added to `integration.yaml` locally, uncommitted / unverified remotely)

## 100-Point Consensus Scorecard (10 Axes × 10 Points)

| Axis | Neon (R1→F) | Opus (R1→F) | Astra (R1→F) | Consensus |
|---|---:|---:|---:|---:|
| 1. Core Functionality & Completeness | 6 → 6 | 6 → 6 | 7 → 6 | **6.0 / 10** |
| 2. Differentiation & Competitive Moat | 7 → 7 | 6 → 6 | 7 → 7 | **6.7 / 10** |
| 3. UX, Visual Polish & HIG / UI Rules | 7 → 6 | 6 → 6 | 7 → 6 | **6.0 / 10** |
| 4. Onboarding & Usability | 5 → 5 | 5 → 4.5 | 5 → 5 | **4.8 / 10** |
| 5. Monetization & Market Readiness | 4 → 4 | 3 → 4 | 5 → 4 | **4.0 / 10** |
| **Product Subtotal** | **29 → 28** | **26 → 26.5** | **31 → 28** | **27.5 / 50** |
| 6. Architecture & Modularity | 8 → 8 | 8 → 7.5 | 8 → 8 | **7.8 / 10** |
| 7. Code Quality & Maintainability | 8 → 8 | 8 → 8 | 8 → 8 | **8.0 / 10** |
| 8. Performance & Resource Efficiency | 8 → 7 | 8 → 7 | 6 → 6 | **6.7 / 10** |
| 9. Security, Privacy & Data Integrity | 6 → 5 | 6 → 5.5 | 6 → 5 | **5.2 / 10** |
| 10. Testing, CI/CD & Release Readiness | 8 → 7 | 5 → 7 | 8 → 6 | **6.7 / 10** |
| **Engineering Subtotal** | **38 → 35** | **35 → 35** | **36 → 33** | **34.3 / 50** |
| **TOTAL** | **67 → 63** | **61 → 61.5** | **67 → 61** | **61.8 / 100** |

## Consensus Priority Matrix (`P0` → `P1` → `P2`)

### P0 — Blocker / Critical
- **[P0-1] Unconfirmed Book Deletion Destroys Annotations & Re-Adds on Sync** (Code + UI | All | Cost: M | `UI: Yes`)
- **[P0-2] Uncommitted Working Tree & Unverified Remote CI / TestFlight Pipeline** (Release | CI/CD | Cost: M | `UI: No`)

### P1 — High / Launch-Critical
- **[P1-1] Zero Local File Import UI & Dead-End Onboarding ("Later")** (Product | All | Cost: M | `UI: Yes`)
- **[P1-2] Unify Remote Book Opening, Download Progress, Error Feedback & Background Transfers** (Code + UI | All | Cost: M–L | `UI: Yes`)
- **[P1-3] Multi-Account Isolation (`jf-<itemId>` collisions) & Silent `persistenceLoadFailed` Recovery** (Security + Code | Core/UI | Cost: M–L | `UI: Yes`)
- **[P1-4] Default `http://` Cleartext Risk & Cover URL `api_key` Header Migration** (Security | Core/UI | Cost: S–M | `UI: Yes`)
- **[P1-5] App Lock Fail-Open When Device Auth Unavailable** (Security | Core/UI | Cost: S | `UI: Yes`)
- **[P1-6] Accessibility (VoiceOver `Button` Tiles, Reader Page-Turn Actions, Dynamic Type, Maple Contrast)** (UI | All | Cost: M | `UI: Yes`)
- **[P1-7] Competitor Brand Names in UI (`iBunkoS` / `Kindle` / `Books`) & Store Metadata / Privacy Links** (Product | All | Cost: S–L | `UI: Yes`)
- **[P1-8] iPhone Landscape Support & `<ruby>` Furigana Rendering** (Product | iPhone / Text EPUB | Cost: M–L | `UI: Yes`)
- **[P1-9] Off-Main Text Pagination & Prose/Webtoon Bookmark Precision** (Performance + Code | Text EPUB / Webtoon | Cost: M–L | `UI: No`)

### P2 — Medium / Polish & Debt
- **[P2-1] Unbounded Image ZIP Extraction & Bulk Download Concurrency Cap + Actual Quality Recording** (Security + Code | Core | Cost: M | `UI: No`)
- **[P2-2] SwiftData `VersionedSchema` / `SchemaMigrationPlan` & Memory-Warning Eviction** (Code | Core | Cost: M | `UI: No`)
- **[P2-3] Visual Polish (System-Aware Default Theme, Duplicate HUD Subtitle, Title Truncation, `%` Rounding, Adaptive iPad Thumbnails, Keyboard Shortcuts)** (UI | iPhone/iPad | Cost: S–M | `UI: Yes`)
- **[P2-4] Next-Volume Transition, Hardcoded `"JP"` Storefront, Stale README & App CI Nonzero-Test Guard** (Product + Code | All | Cost: S–M | `UI: Yes`)

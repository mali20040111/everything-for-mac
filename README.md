<div align="center">

# Everything

**Sub-millisecond native macOS file, semantic app & local AI chat search for Apple Silicon.**  
*Zero Spotlight · ~46 B/entry RAM · 0.0% Idle CPU · Semantic App Aliases · Built-in Preview Pane · 7 AI Platforms · Local MCP Server.*

<p>
  <a href="https://github.com/mali20040111/everything-for-mac/releases/latest"><img src="https://img.shields.io/badge/release-v1.0.7-2563eb?style=flat-square" alt="Release v1.0.7"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-111827?style=flat-square" alt="macOS 14+ Apple Silicon">
  <img src="https://img.shields.io/badge/memory-~46%20B%2Fentry-059669?style=flat-square" alt="~46 bytes/entry RAM">
  <img src="https://img.shields.io/badge/idle%20CPU-0.0%25-0d9488?style=flat-square" alt="0.0% idle CPU">
  <img src="https://img.shields.io/badge/MCP-Built--in%20Server-7c3aed?style=flat-square" alt="Built-in MCP Server">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-4b5563?style=flat-square" alt="MIT License"></a>
</p>

<p>
  <a href="https://github.com/mali20040111/everything-for-mac/releases/latest"><b>Download v1.0.7</b></a>
  &nbsp;·&nbsp;
  <a href="./README.zh-CN.md">简体中文</a>
  &nbsp;·&nbsp;
  <a href="#why-everything">Why Everything</a>
  &nbsp;·&nbsp;
  <a href="#highlights">Highlights</a>
  &nbsp;·&nbsp;
  <a href="#benchmarks">Benchmarks</a>
  &nbsp;·&nbsp;
  <a href="#built-in-mcp-server">MCP Server</a>
  &nbsp;·&nbsp;
  <a href="#installation--build">Install</a>
</p>

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/search-en-dark.png">
  <img src="./assets/readme/search-en-light.png" width="100%" alt="Everything search panel with real-time syntax highlighting, live results, built-in Preview Pane, and clickable Copy Path footer">
</picture>

</div>

---

## Overview

**Everything** brings Windows Everything's instant, keystroke-by-keystroke full-disk search to Apple Silicon Macs — and goes far beyond plain filename lookup for modern developers and AI workflows.

Instead of relying on Spotlight (`mds`), it scans volumes directly with `getattrlistbulk`, packs filenames into a tightly compressed **Structure-of-Arrays (SoA)** index (**~46 bytes/entry**, ~16 MB for 350K files), syncs changes via coalesced **FSEvents**, launches apps semantically by localized name/category/alias, previews files & local AI chats side by side, and exposes your index safely to coding agents via a **built-in zero-dependency MCP server**.

---

## Why Everything?

How **Everything** compares with common macOS search & launcher tools:

| Dimension | macOS Spotlight | Raycast / Alfred | Heavy Trigram Port (`MacEverything`) | **Everything (this project)** |
| --- | --- | --- | --- | --- |
| **Search Speed (350K+ files)** | Often lags / stalls on `mds` re-index | Relies on Spotlight for file search | Sub-ms, but heavy index RAM | **0.09–0.26 ms** median (64B ARM64 NEON + O(N) bucket sort) |
| **Index Memory Footprint** | System `mds_stores` spikes | Depends on Spotlight + extensions | GB-scale Trigram inverted index | **~46 B/entry** (~16 MB array / ~83 MB total RSS) |
| **Idle CPU / GPU / Battery** | Periodic `mds` CPU spikes | Electron/extension background work | Multi-file WAL & heavier wakeups | **0.0% idle CPU** (O(1) `appVersion`, coalesced FSEvents, inactive hidden blur) |
| **Power-User File Syntax** | Limited (`kind:`, `date:`) | Basic file filters | Full Everything syntax | **Full Everything syntax** + live Undo-safe syntax coloring & Ghost autocomplete |
| **Semantic App Launching** | Localized name & `MDItemKeywords` | Built-in + manual aliases | Filename only | **3-Layer Semantic App Search** (localized name + `Info.plist`/categories + curated ecosystem + custom aliases + Pinyin + Frecency) |
| **Chinese Pinyin Support** | Limited / slow cold start | Partial via plugins | Basic | **28× faster cold Pinyin** (compiled 20,992-Han static table, 8.2 ms cold) |
| **Built-in File Preview** | Quick Look only | Quick Look / basic | Limited | **Hybrid Preview Pane (`⌘P`)** with 1px draggable split, code highlight, PDF/image cache, 1-click **Copy Path**, + reliable Quick Look `Esc` |
| **Local AI Chat Search** | None | None | None | **7 AI Platforms** (Claude Code, Codex, Antigravity, Cursor, DeepSeek Harness, OpenCode, WorkBuddy) |
| **Local MCP Server** | None | None | File search only | **Built-in `everything-mcp`** (`0600` Unix socket, file + AI chat tools, 1-click Settings setup) |
| **Dependencies & License** | Closed macOS | Proprietary / Paid Pro | Open-source | **Zero third-party deps · Pure Swift + C · MIT** |

---

## Highlights

### 1. Sub-Millisecond ARM64 NEON Engine & 28× Faster Cold-Start Pinyin
- **64-Byte Unrolled ARM64 NEON Engine** (`Sources/CMacEverything/cmaceverything.c`): Single-op ASCII case folding (`vorrq_u8(v, 0x20)`), exponential gallop + binary lookup on `nameOff[]`, software `__builtin_prefetch`, and fused single-pass C filter/score routines (`ext:`, `noext:`, `size:`, `dm:`, `depth:`, `len:`, `kind:`).
- **O(N) Bucket Sort & Zero-Churn `ScratchPool`**: 4096-bucket counting sort with compacted histogram copies, parallel large-result bucket merges, SIMD-accelerated anchored regex prefixes (`^IMG_\d+`), and SWAR + SplitMix64 16-slot prefetched hashing (`buildHash` 7.2× faster).
- **25×–28× Faster First Pinyin Search**: Compiles all 20,992 Han readings into the binary (`PinyinTable.swift`) and reads pre-indexed Pinyin keys directly — cutting cold-start `wd` search from **232.54 ms → 8.22 ms** ([`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md)).
- **Hardened Single-File Persistence**: Direct-read loading (~2.5 ms cold load), `F_NOCACHE` index writes (zero OS page-cache pollution), `UUID` + `O_EXCL` atomic saves, and vectorized `sift_validate_index` integrity checks.

### 2. Three-Layer Semantic App Search & Custom Aliases *(New in v1.0.6)*
Pure filename search misses apps whose disk name differs from how you think of them (`Terminal.app` vs `终端`, `Ghostty.app` vs `终端`/`terminal`, `NeteaseMusic.app` vs `网易云`/`音乐`). Everything solves this without bloating the core file index:
- **Layer 1 — Automatic macOS Bundle Extraction**: Incrementally reads localized display names, `MDItemKeywords` from `Info.plist` / `InfoPlist.strings`, high-signal `LSApplicationCategoryType`, and strict document types / URL schemes (auto-discovering terminals, browsers, mail clients, archivers, media players, PDF/Markdown apps with zero hardcoding — while strictly excluding false positives like VS Code, Xcode, or Shadowrocket from terminal searches). Includes bilingual concept expansion + automatic Pinyin.
- **Layer 2 — Curated Silent-App Fallback**: Covers popular apps that omit bundle keywords (e.g. `Maccy` → clipboard, `PixPin` → screenshot, `Clash Verge`/`v2rayN` → proxy, `Spotify`/`QQMusic` → music, `WeChat`/`Telegram` → chat).
- **Layer 3 — User Custom Aliases (Right-Click + Settings)**: Right-click any `.app` → **Set Search Aliases…** or manage all custom aliases in **Settings → App Search Aliases**; supports commas, spaces, quoted phrases, and instant Pinyin matching.
- **Relevance-Merged Ranking + Frecency**: Ranked on the exact same score scale as C file hits (Localized Exact > Custom Alias > Category/Keyword > Generic File Substring) and boosted by `FrecencyStore` — open `Ghostty` twice and it naturally rises above `Terminal`.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/app-semantic-en-dark.png">
    <img src="./assets/readme/app-semantic-en-light.png" width="100%" alt="Everything 3-layer semantic app search finding both Terminal.app and Ghostty.app with highlighted match badges">
  </picture>
</p>

### 3. Real-Time Syntax Highlighting, Ghost Autocomplete & Extended Filters
- **Files tab (new in v1.0.7)** excludes folders and apps. Pass `"kind": "file"` to `search_files` or `recent_files` in MCP for the same results.
- **Undo-Safe Syntax Coloring** (`Sources/MacEverythingApp/SearchField.swift`): Highlights filters, values, quoted phrases, and logical operators (`|`, `!`) in real time without polluting `⌘Z` Undo history.
- **Inline Ghost Autocomplete**: Predicts completions from saved queries, search history, and filter keywords — press `Tab` or end-of-line `→` to accept.
- **Everything-Style Extended Syntax**: Category shorthands (`music:`, `audio:`, `video:`, `movie:`, `image:`, `pic:`, `photo:`, `doc:`, `document:`, `app:`, `application:`, `exe:`, `code:`, `archive:`, `zip:`, `dir:`, standalone or inline like `music:bach`) plus `file:`, `folder:`, `ext:`, `noext:`, `kind:`, `depth:`, `len:`, `parent:`, `ww:`, `wfn:`, `size:>=`/`<=`, `dm:`, `regex:`, `case:`, globs, and subtree paths.
- **Explicit Ascending / Descending Sort**: `Name (A → Z / Z → A)`, `Date Modified (New → Old / Old → New)`, and `Size (Large → Small / Small → Large)` with live direction arrows on both empty and filtered queries.

### 4. Hybrid Preview Pane, Clickable Footer & Ultra-Low Idle Energy
- **Lazy Hybrid Preview Pane (`⌘P`)**: Minimalist **1px draggable split divider** (double-click to reset, ratio persisted), overlay scrollers, roomy 94pt metadata footer with middle-truncated filename/path tooltips and an inline **Copy Path** button; previews images (dimensions + off-main-thread decode & 24-item session cache purged on hide), PDFs, syntax-highlighted code/Markdown/JSON/YAML, folders, ZIP/TAR archives, Quick Look thumbnails, and AI chat transcripts.
- **Clickable Footer Bar & Reliable Quick Look `Esc`**: Displays **`⌥⌘C Copy Path`** alongside Open, Reveal, Preview, Copy File, and Syntax — every footer hint is hoverable & clickable with responsive width fitting; opening Quick Look (`Space` / `⌘Y`) activates cleanly and installs a local key monitor so `Esc` / `Space` always dismisses preview and returns focus to Everything.
- **Built for 0.0% Idle CPU & Minimal Energy Impact**:
  - **`IndexStore.appVersion` O(1) Tracking**: Unrelated filesystem writes never scan the index to refresh apps (0 background scans while idle).
  - **Coalesced FSEvents & Timers**: Removes `kFSEventStreamCreateFlagNoDefer` (`0.35s` burst coalescing) and adds power-saving `tolerance`/`leeway` across all timers.
  - **Zero Idle GPU Backdrop Blur**: Switches `NSVisualEffectView` to `.inactive` and purges preview bitmap caches as soon as the panel hides.
- **Developer Shortcuts**: `⌘T` opens the folder in Terminal (Ghostty, Warp, iTerm2, Terminal); `⌘E` opens in Editor (Antigravity, Cursor, VS Code, Zed, Windsurf, Xcode); `⌘D` pins/unpins saved searches.

### 5. Local AI Chat Search Across 7 Platforms
- **Supported Platforms**: **Claude Code** (CLI & Desktop), **Codex**, **WorkBuddy**, **Antigravity**, **DeepSeek Harness**, **Cursor**, and **OpenCode**.
- **Two-Level Platform → Project Browsing**: Empty query groups chats by installed platform; drilling in groups by project folder via SQL `GROUP BY` (plus `General` for unassigned chats) — click, `↵`, or `→` to enter (`←` / `Esc` to go back); type anywhere for instant scoped or cross-platform full-text search.
- **Strict Presence Visibility & Zero-CPU Sync Controls**: Uninstalled tools stay completely hidden; WAL-safe read-only ingestion (`-shm` excluded), optional **Real-time background sync** toggle + manual **Sync Now**, Pinyin title search, `dm:` date filtering, archived chat toggle, and Codex/Antigravity/OpenCode hygiene fixes.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/ai-topics-en-dark.png">
    <img src="./assets/readme/ai-topics-en-light.png" width="100%" alt="Everything local AI Chats full-text search across 7 platforms with live Preview Pane">
  </picture>
</p>

### 6. Built-in MCP Server (`everything-mcp`)
- Bundled zero-dependency MCP stdio binary inside `Everything.app/Contents/MacOS/everything-mcp` over an owner-only (`0600`) Unix Domain Socket (`~/Library/Application Support/Everything/ipc.sock`).
- **One-Click Client Setup** in Settings for detected clients (**Claude Code**, **Claude Desktop**, **Codex**, **Antigravity**, **Cursor**, **OpenCode**).

---

## Benchmarks

Measured on **Apple M4 (10-core)** with Release builds of `maceverything-cli` on a real macOS index (**351K–361K entries**; array footprint **46.4 bytes/entry**, ~16.3 MB; live app idle **0.0% CPU**, **~83 MB RSS**):

### Hot Search — Single Volume (~351K entries) & Multi-Volume (2.34M entries)
| Workload | Baseline (median / p95) | **Everything** (median / p95) | Speedup |
| --- | ---: | ---: | ---: |
| `buildHash` (hash table build) | 53.59 ms | **5.81 ms** | **9.2×** |
| `a` (178K hits) | 13.43 / 19.99 ms | **1.34 / 1.59 ms** | **10.0×** |
| `e` (64K hits) | 5.19 / 6.45 ms | **1.40 / 1.67 ms** | **3.7×** |
| `re` (11.5K hits) | 0.98 / 1.11 ms | **0.26 / 0.44 ms** | **3.8×** |
| `kind:image` (8.8K hits) | 0.28 / 0.28 ms | **0.11 / 0.12 ms** | **2.5×** |
| `dm:7d ext:md` (fused C filter) | 0.41 ms | **0.14 / 0.18 ms** | **3.0×** |
| `regex:^IMG_\d+` | 1.32 / 1.34 ms | **0.09 / 0.14 ms** | **15.3×** |
| Multi-vol `a` (2.34M entries) | 18.66 / 19.52 ms | **1.74 / 2.01 ms** | **10.7×** |
| Multi-vol `kind:image` (2.34M entries) | 6.76 / 6.94 ms | **0.70 / 0.72 ms** | **9.7×** |

### Cold-Start First Search (~359K real entries, fresh process per run)
| Workload | Before Cold-Load Opt (P50) | **Everything** (P50) | Speedup |
| --- | ---: | ---: | ---: |
| First search `wd` | 232.54 ms | **8.22 ms** | **28.3×** |
| First search `file:wd` | 232.97 ms | **8.69 ms** | **26.8×** |
| First search `wd ext:md` | 233.77 ms | **8.43 ms** | **27.7×** |
| `IndexStore.load` alone | 2.10 ms | **1.89–2.51 ms** | **~1.1×** |

Full cold-load report & reproducible benchmark script: [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) · [`Tests/Scripts/benchmark_cold_load.py`](./Tests/Scripts/benchmark_cold_load.py).

---

## Built-in MCP Server

Give any local coding agent sub-millisecond file and AI chat lookup without spawning `find` / `mdfind`:

| MCP Tool | Description |
| --- | --- |
| `search_files` | Search indexed files using full Everything syntax (`ext:`, `depth:`, `parent:`, `ww:`, `wfn:`, `size:`, `dm:`, `regex:`, Pinyin) |
| `recent_files` | Retrieve recently modified files (optionally filtered by kind) |
| `index_status` | Inspect indexed entry counts, mounted volumes, and installed AI platforms |
| `search_ai_topics` | Full-text search across indexed local AI conversations (optionally scoped by platform) |
| `read_ai_topic` | Read message previews for a matched AI conversation |

Open **Settings → AI Integration (MCP)** for one-click configuration, or point your MCP client to `/Applications/Everything.app/Contents/MacOS/everything-mcp`.

---

## Search Syntax & Keyboard Shortcuts

Select **Files** to search across formats, including files with unknown or missing extensions. This excludes folders, apps, and AI chats. From **All**, press Tab to select **Files** when no autocomplete suggestion is visible. The `file:` query still includes apps.

### Search Syntax
| Input | Meaning |
| --- | --- |
| `终端`, `zd`, `music`, `截图` | 3-layer semantic app search (localized names, `MDItemKeywords`, categories, curated & custom aliases) + Pinyin |
| `wd`, `wendang` | Pinyin initials or full Pinyin (filenames, app aliases, and AI chat titles) |
| `foo bar` / `foo \| bar` / `!node_modules` | AND / OR / exclude matching names or ancestor folders |
| `*.png` / `~/Desktop/ png` | Wildcards / restrict to directory subtree |
| `ext:pdf,docx` / `noext:` | By extension / files without an extension |
| `file:` / `folder:` / `dir:` | Files only (`file:report`) / folders only (`folder:src`, `dir:`) |
| `music:` / `video:` / `app:` | Category shorthands (`audio:`, `music:`, `video:`, `movie:`, `image:`, `pic:`, `photo:`, `doc:`, `document:`, `app:`, `application:`, `exe:`, `code:`, `archive:`, `zip:`) |
| `kind:code` | Filter by kind (`folder`, `app`, `doc`, `image`, `video`, `audio`, `code`, `archive`) |
| `size:>=10mb` / `dm:7d` | Size (`>`, `>=`, `<`, `<=`, `..`) / modified date (`dm:today`, `dm:week`, `dm:2026-10-01`) |
| `depth:<=3` / `len:>20` | Directory depth / filename byte length |
| `parent:Sources` | Direct parent folder name match |
| `ww:test` / `wfn:Package.swift` | Whole-word match (`wholeword:`) / exact filename match (`wholefilename:`) |
| `regex:^IMG_\d+` / `case:README` | Regular expression / case-sensitive match |

### Keyboard Shortcuts
| Key | Action |
| --- | --- |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>F</kbd> | Toggle search panel (configurable in Settings) |
| <kbd>Return</kbd> / <kbd>⌘</kbd><kbd>Return</kbd> | Open / Reveal in Finder |
| <kbd>⌘</kbd><kbd>P</kbd> | Toggle built-in Hybrid Preview Pane |
| <kbd>⌘</kbd><kbd>T</kbd> / <kbd>⌘</kbd><kbd>E</kbd> | Open folder in Terminal / Open selection in Editor |
| <kbd>⌘</kbd><kbd>D</kbd> | Pin / unpin current query to Saved Searches |
| <kbd>Tab</kbd> / end-of-line <kbd>→</kbd> | Accept Ghost autocomplete suggestion (`Tab` cycles filters otherwise) |
| <kbd>Click</kbd> / <kbd>↵</kbd> / <kbd>→</kbd> / <kbd>←</kbd> | Browse AI Chats by platform & project (enter / go back) |
| <kbd>Space</kbd> / <kbd>⌘</kbd><kbd>Y</kbd> | Quick Look preview (`Esc` / `Space` always returns cleanly to Everything) |
| <kbd>⌘</kbd><kbd>C</kbd> / <kbd>⌥</kbd><kbd>⌘</kbd><kbd>C</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>C</kbd> | Copy file(s) / Copy path(s) (also clickable in Preview Pane & Footer) / Copy name(s) |
| <kbd>⌘</kbd><kbd>⌫</kbd> | Move to Trash (supports Shift multi-select batch trash) |
| <kbd>⌘</kbd><kbd>1</kbd>…<kbd>9</kbd> / <kbd>⌘</kbd><kbd>K</kbd> / <kbd>⌘</kbd><kbd>/</kbd> / <kbd>⌘</kbd><kbd>Q</kbd> | Jump to filter tab / Clear search / Syntax reference / Quit Everything |

---

## Installation & Build

### Option 1: Prebuilt Release (Recommended)
1. Download **`Everything-v1.0.7-arm64.dmg`** (drag `Everything.app` to `Applications`) or `.zip` from [**GitHub Releases**](https://github.com/mali20040111/everything-for-mac/releases/latest).
2. Because this open-source build uses ad-hoc signing (not Apple-notarized), clear the quarantine attribute once if macOS warns on first launch:
   ```sh
   xattr -cr "/Applications/Everything.app"
   ```
   Then launch the app and press `⇧⌘F`.

### Option 2: Build from Source
Requires **macOS 14+**, **Apple Silicon**, and **Xcode Command Line Tools** (full Xcode is only required for `swift test`):

```sh
git clone https://github.com/mali20040111/everything-for-mac.git
cd everything-for-mac
scripts/install.sh     # builds Release, installs /Applications/Everything.app, and cleans build/
```

- **Keep Full Disk Access across rebuilds**: Run `scripts/create-signing-cert.sh` once to create a local self-signed certificate so macOS preserves Full Disk Access across `scripts/install.sh` rebuilds.
- **Run tests & benchmarks**:
  ```sh
  swift test
  .build/release/maceverything-cli bench --db "$HOME/Library/Application Support/Everything/index.maceverything"
  .build/release/maceverything-cli multi-bench --db "$HOME/Library/Application Support/Everything/index.maceverything"
  ```
- **Uninstall**: Quit the app and remove `/Applications/Everything.app` and `~/Library/Application Support/Everything`.

---

## Architecture & Privacy

- **100% Local & Private**: File indexes, custom app aliases, frecency history, AI chat indexes, and the `0600` local MCP socket stay strictly in `~/Library/Application Support/Everything/` with zero telemetry or uploads. Manual "Check for Updates" queries only this repository's GitHub Releases API.
- **Zero Third-Party Dependencies**: Pure Swift 5 + a single C target (`CMacEverything`) using Apple system frameworks only.
- **Project Layout**:
  - `Sources/CMacEverything` — 64B NEON search, fused scoring, whole-word matching, prefetching, `getattrlistbulk`, SWAR/SplitMix64 hash, vectorized validation
  - `Sources/MacEverythingCore` — Scanner, SoA index with O(1) `appVersion`, compiled `PinyinTable`, query parser, O(N) bucket-sort searcher, coalesced FSEvents updater, `F_NOCACHE` persistence, `FrecencyStore`
  - `Sources/MacEverythingApp` — AppKit panel, `SearchField` syntax highlighter & Ghost overlay, `AppSemanticIndex` & `AppAliasStore`, `PreviewPane` (cached decode + Copy Path), clickable `FooterBar`, `LocalIPCServer`, `MCPConfigManager`, `DeveloperActions`, `SavedSearches`, Settings, `AITopics/`
  - `Sources/maceverything-mcp` — Standalone zero-dependency MCP stdio proxy bundled in `Everything.app` as `everything-mcp`
  - `Sources/maceverything-cli` — CLI scanner, query tester, and single/multi-volume benchmark tool

Deep-dive docs: [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md) · [`docs/AI_TOPICS.md`](./docs/AI_TOPICS.md) · [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) · [`AGENTS.md`](./AGENTS.md).

---

## Design Inspirations, Advantages & Acknowledgments

Everything stands on the shoulders of **two remarkable open-source projects**, combining the ultra-compact native architecture of the first with the power-user & AI-agent workflow ideas of the second — while adding semantic app launching, 0.0% idle energy engineering, and 7-platform AI chat search:

| Reference Project | What Inspired Us | How Everything Goes Further |
| --- | --- | --- |
| [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find)<br>by Lin Zhihuang (MIT) | Compact ~46 B/entry SoA index, `getattrlistbulk` scanning, APFS dual-device & FSEvents live syncing, native AppKit foundation | **2×–15× faster** hot search (64B NEON + fused C scoring + O(N) bucket sort + SWAR/SplitMix64 hash), **28× faster** cold Pinyin first-search (compiled 20,992-Han table), **3-layer Semantic App Search & Custom Aliases**, explicit Asc/Desc sorting, draggable Hybrid Preview Pane (`⌘P`) with 1-click Copy Path & session cache, clickable FooterBar, Frecency ranking, `⌘T`/`⌘E`/`⌘D` actions, O(1) `appVersion` + low-energy idle wakeups, and 4 more AI platforms (Antigravity, Harness, Cursor, OpenCode) |
| [**joshua-wu/MacEverything**](https://github.com/joshua-wu/MacEverything) | Everything-style filters (`depth:`, `len:`, `parent:`, `ww:`, `wfn:`), live syntax highlighting + Ghost autocomplete, `F_NOCACHE` persistence, `__builtin_prefetch`, Unix Socket IPC + local MCP Server | Preserves **~46 B/entry RAM** (~16 MB for 350K files) instead of GB-scale Trigram inverted indices; preserves **single-file atomic persistence** (`UUID` + `O_EXCL` + vectorized validation) instead of multi-file WAL; adds **Semantic App Search**, **Preview Pane**, **AI chat MCP tools**, and **one-click Settings client setup** |

- **License**: Released under the [**MIT License**](./LICENSE) (`Copyright (c) 2026 Betsy (mali20040111)` & `Copyright (c) 2026 Lin Zhihuang`).
- **Maintained by**: **Betsy ([@mali20040111](https://github.com/mali20040111))** together with **Antigravity**.

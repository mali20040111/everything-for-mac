<div align="center">

# Everything

**Sub-millisecond native macOS file & local AI conversation search for Apple Silicon.**  
*Zero Spotlight. ~47 bytes/entry RAM. Built-in Preview Pane, Everything Filters, 7 AI Platforms & Local MCP Server.*

<p>
  <a href="https://github.com/mali20040111/everything-for-mac/releases/latest"><img src="https://img.shields.io/badge/release-v1.0.5-2563eb?style=flat-square" alt="Release v1.0.5"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-111827?style=flat-square" alt="macOS 14+ Apple Silicon">
  <img src="https://img.shields.io/badge/memory-~47%20B%2Fentry-059669?style=flat-square" alt="~47 bytes/entry RAM">
  <img src="https://img.shields.io/badge/MCP-Built--in%20Server-7c3aed?style=flat-square" alt="Built-in MCP Server">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-4b5563?style=flat-square" alt="MIT License"></a>
</p>

<p>
  <a href="https://github.com/mali20040111/everything-for-mac/releases/latest"><b>Download v1.0.5</b></a>
  &nbsp;·&nbsp;
  <a href="./README.zh-CN.md">简体中文</a>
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
  <img src="./assets/readme/search-en-light.png" width="100%" alt="Everything search panel with real-time syntax highlighting, live results, and built-in Preview Pane">
</picture>

</div>

---

## Overview

**Everything** brings Windows Everything's instant, keystroke-by-keystroke file search to Apple Silicon Macs — and extends it for modern developer & AI workflows.

Instead of relying on Spotlight, it scans your disks directly with `getattrlistbulk`, stores filenames in a tightly packed **Structure-of-Arrays (SoA)** index (**~47 bytes/entry**, ~17 MB for 360K files), tracks live changes via **FSEvents**, previews files and AI conversations side by side, and exposes your local index safely to coding agents via a **built-in MCP server**.

---

## Highlights

### 1. Sub-Millisecond Search & 28× Faster Cold-Start Pinyin
- **64-Byte Unrolled ARM64 NEON Engine** (`Sources/CMacEverything/cmaceverything.c`): Single-op ASCII case folding (`vorrq_u8(v, 0x20)`), exponential gallop + binary lookup on `nameOff[]`, software `__builtin_prefetch` in candidate loops, and fused single-pass C filter/score routines (`ext:`, `noext:`, `size:`, `dm:`, `depth:`, `len:`, `kind:`).
- **O(N) Bucket Sort & Zero-Churn `ScratchPool`**: 4096-bucket counting sort with compacted histogram copies, parallel large-result bucket merges, parallel empty-query scanning, SIMD-accelerated anchored regex prefixes (`^IMG_\d+`), and SWAR + SplitMix64 16-slot prefetched hashing (`buildHash` 7.2× faster).
- **25×–28× Faster First Pinyin Search**: Compiles the complete 20,992-Han reading table into the binary (`PinyinTable.swift`) and reads pre-indexed Pinyin keys directly during search — cutting cold-start `wd` search from **232.54 ms → 8.22 ms** (see [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md)).
- **Hardened Single-File Persistence**: Direct-read loading into mutable SoA buffers, `F_NOCACHE` index writes (zero OS page-cache pollution), `UUID` + `O_EXCL` atomic concurrent saves, and vectorized `sift_validate_index` integrity checks.

### 2. Real-Time Syntax Highlighting, Ghost Autocomplete & Extended Filters
- **Undo-Safe Syntax Coloring** (`Sources/MacEverythingApp/SearchField.swift`): Highlights filter names, values, quoted phrases, and logical operators (`|`, `!`) in real time without polluting `⌘Z` Undo history.
- **Inline Ghost Autocomplete**: Suggests completions from saved queries, search history, and filter keywords — press `Tab` or end-of-line `→` to accept.
- **Everything-Style Extended Syntax**: Supports category shorthands (`music:`, `audio:`, `video:`, `movie:`, `image:`, `pic:`, `photo:`, `doc:`, `document:`, `app:`, `application:`, `exe:`, `code:`, `archive:`, `zip:`, `dir:`, with optional inline keywords like `music:bach` or `video:demo`) alongside `file:`, `folder:`, `ext:`, `noext:`, `kind:`, `depth:`, `len:`, `parent:`, `ww:`/`wholeword:`, `wfn:`/`wholefilename:`, inclusive `size:>=`/`<=`, `dm:`, `regex:`, `case:`, globs, and subtree paths.
- **Explicit Ascending / Descending Sort**: Choose `Name (A → Z / Z → A)`, `Date Modified (New → Old / Old → New)`, or `Size (Large → Small / Small → Large)` with a live direction indicator — works on both empty and filtered queries.

### 3. Built-in Hybrid Preview Pane & Developer Workflow
- **Lazy Hybrid Preview Pane (`⌘P`)**: Instantiated on first use with a **draggable split divider** (double-click to reset, width remembered); previews images (with dimensions), PDFs (page count & render), syntax-highlighted code/Markdown/JSON/YAML, folders, ZIP/TAR archives, Quick Look thumbnails, and AI conversation transcripts.
- **Frecency Ranking (`FrecencyStore`)**: Learns from what you open with smooth half-life decay, boosting frequent targets within the top 300 prefix without copying the tail.
- **Developer Shortcuts**: `⌘T` opens the folder in your Terminal (Ghostty, Warp, iTerm2, Terminal); `⌘E` opens items in your Editor (Antigravity, Cursor, VS Code, Zed, Windsurf, Xcode); `⌘D` pins/unpins saved searches.
- **Flexible Index Scopes**: One-click **Everything Full-Disk Mode**, plus toggles for `CoreServices/Applications`, Trash/Caches, dependency directories, package contents, and mounted `.dmg` / external volumes.

### 4. Local AI Conversation Search Across 7 Platforms
- **Supported Platforms**: **Claude Code** (CLI & Desktop), **Codex**, **WorkBuddy**, **Antigravity**, **DeepSeek Harness**, **Cursor**, and **OpenCode**.
- **Two-Level Platform → Project Browsing**: Empty query in the AI Topics tab groups conversations by installed platform, and entering a platform neatly groups them by project folder via SQL `GROUP BY` (plus a `General` folder for unassigned chats) — single-click, double-click, `↵`, or `→` to drill in (`←` / `Esc` to step back); type immediately for instant scoped or cross-platform full-text search.
- **Strict Presence Visibility**: Uninstalled AI tools with zero cached topics stay completely hidden across Settings, AI Topics, and MCP.
- **Resilient Local Sync & Zero-CPU Controls**: Read-only SQLite/JSONL ingestion with B-tree PK range scans (Cursor), WAL-safe busy retry (`-shm` excluded to prevent self-triggering loops), optional **Real-time background sync** toggle + manual **Sync Now** button, UTF-8 fast-path Pinyin title search, `dm:` date filtering, archived topic toggle, Codex deleted-thread tracking, and Antigravity/OpenCode subagent filtering.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/ai-topics-en-dark.png">
    <img src="./assets/readme/ai-topics-en-light.png" width="100%" alt="Everything AI Topics view browsing local conversations across platforms with live Preview Pane">
  </picture>
</p>

### 5. Built-in MCP Server (`everything-mcp`)
- Bundled zero-dependency MCP stdio binary inside `Everything.app/Contents/MacOS/everything-mcp` communicating over an owner-only (`0600`) Unix Domain Socket (`~/Library/Application Support/Everything/ipc.sock`).
- **One-Click Client Setup** in Settings for detected clients (**Claude Code**, **Claude Desktop**, **Codex**, **Antigravity**, **Cursor**, **OpenCode** — automatically showing only clients installed on your Mac).

---

## Benchmarks

Measured on **Apple M4 (10-core)** with Release builds of `maceverything-cli` on a real macOS index (~359K entries; memory stays **~47.3 bytes/entry**, ~17 MB array footprint):

### Hot Search — Single Volume (~344K entries) & Multi-Volume (2.34M entries)
| Workload | Baseline (median / p95) | **Everything** (median / p95) | Speedup |
| --- | ---: | ---: | ---: |
| `buildHash` (hash table build) | 53.59 ms | **7.45 ms** | **7.2×** |
| `a` (180K hits) | 13.43 / 19.99 ms | **1.32 / 1.59 ms** | **10.2×** |
| `e` (64K hits) | 5.19 / 6.45 ms | **1.32 / 1.51 ms** | **3.9×** |
| `re` (12.5K hits) | 0.98 / 1.11 ms | **0.28 / 0.37 ms** | **3.5×** |
| `kind:image` (8K hits) | 0.28 / 0.28 ms | **0.11 / 0.12 ms** | **2.7×** |
| `regex:^IMG_\d+` | 1.32 / 1.34 ms | **0.09 / 0.11 ms** | **14.2×** |
| Multi-vol `a` (2.34M entries) | 18.66 / 19.52 ms | **1.74 / 2.01 ms** | **10.7×** |
| Multi-vol `kind:image` (2.34M entries) | 6.76 / 6.94 ms | **0.77 / 0.87 ms** | **8.8×** |

In **v1.0.1** (~361K real entries), pushing `ext:` / `noext:` / `size:` / `dm:` / `depth:` / `len:` into the fused C filter/score path further accelerated filtered queries over v1.0.0: `dm:7d ext:md` **0.409 → 0.117 ms (3.50×)** and `ext:png` **0.352 → 0.157 ms (2.24×)**, while multi-volume (2.36M entries) `item` (2.0M hits) dropped **7.38 → 6.57 ms** and `kind:image` reached **0.70 ms** (p95 **0.72 ms**).

### Cold-Start First Search (~359K real entries, fresh process per run)
| Workload | Before Cold-Load Opt (P50) | **Everything** (P50) | Speedup |
| --- | ---: | ---: | ---: |
| First search `wd` | 232.54 ms | **8.22 ms** | **28.3×** |
| First search `file:wd` | 232.97 ms | **8.69 ms** | **26.8×** |
| First search `wd ext:md` | 233.77 ms | **8.43 ms** | **27.7×** |
| `IndexStore.load` alone (31 pairs) | 2.10 ms | **1.89 ms** | **1.11×** |
| Debug panel snapshot `wd` (AppKit + PNG) | 558.89 ms | **298.53 ms** | **1.87×** |

Full cold-load report & reproducible benchmark script: [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) · [`Tests/Scripts/benchmark_cold_load.py`](./Tests/Scripts/benchmark_cold_load.py).

---

## Built-in MCP Server

Give any local coding agent sub-millisecond file and AI conversation lookup without shell spawning or `find`/`mdfind` overhead.

| MCP Tool | Description |
| --- | --- |
| `search_files` | Search indexed files using full Everything syntax (`ext:`, `depth:`, `parent:`, `ww:`, `wfn:`, `size:`, `dm:`, `regex:`, Pinyin) |
| `recent_files` | Retrieve recently modified files (optionally filtered by kind) |
| `index_status` | Inspect indexed entry counts, mounted volumes, and installed AI platforms |
| `search_ai_topics` | Full-text search across indexed local AI conversations (optionally scoped by platform) |
| `read_ai_topic` | Read message previews for a matched AI conversation |

Open **Settings → Local MCP Server** to enable one-click integration for your installed AI clients, or configure manually with `/Applications/Everything.app/Contents/MacOS/everything-mcp`.

---

## Search Syntax & Keyboard Shortcuts

### Search Syntax
| Input | Meaning |
| --- | --- |
| `wd`, `wendang` | Pinyin initials or full Pinyin (filenames and AI topic titles) |
| `foo bar` / `foo \| bar` / `!node_modules` | AND / OR / exclude matching names or ancestor folders |
| `*.png` / `~/Desktop/ png` | Wildcards / restrict to directory subtree |
| `ext:pdf,docx` / `noext:` | By extension / files without an extension |
| `file:` / `folder:` / `dir:` | Files only (`file:report`) / folders only (`folder:src`, `dir:`) |
| `music:` / `video:` / `application:` | Category shorthands (`audio:`, `music:`, `video:`, `movie:`, `image:`, `pic:`, `photo:`, `doc:`, `document:`, `app:`, `application:`, `exe:`, `code:`, `archive:`, `zip:`) — works standalone (`music:`) or inline (`music:bach`) |
| `kind:code` | Filter by kind (`folder`, `app`, `doc`, `image`, `video`, `audio`, `code`, `archive`, plus aliases like `kind:music`) |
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
| <kbd>Click</kbd> / <kbd>↵</kbd> / <kbd>→</kbd> / <kbd>←</kbd> | Browse AI Topics by platform (enter / go back) |
| <kbd>Space</kbd> / <kbd>⌘</kbd><kbd>Y</kbd> | Quick Look preview (supports multi-select & empty-field Space) |
| <kbd>⌘</kbd><kbd>C</kbd> / <kbd>⌥</kbd><kbd>⌘</kbd><kbd>C</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>C</kbd> | Copy file(s) / Copy path(s) / Copy name(s) |
| <kbd>⌘</kbd><kbd>⌫</kbd> | Move to Trash (supports Shift multi-select batch trash) |
| <kbd>⌘</kbd><kbd>1</kbd>…<kbd>9</kbd> / <kbd>⌘</kbd><kbd>K</kbd> / <kbd>⌘</kbd><kbd>/</kbd> / <kbd>⌘</kbd><kbd>Q</kbd> | Jump to filter tab / Clear search / Syntax reference / Quit Everything |

---

## Installation & Build

### Option 1: Prebuilt Release (Recommended)
1. Download **`Everything-v1.0.5-arm64.dmg`** (drag `Everything.app` to `Applications`) or `.zip` from [**GitHub Releases**](https://github.com/mali20040111/everything-for-mac/releases/latest).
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

- **100% Local & Private**: File indexes, frecency history, AI topic indexes, and the `0600` local MCP socket all remain strictly in `~/Library/Application Support/Everything/` with zero telemetry or uploads. Manual "Check for Updates" queries only this repository's GitHub Releases API.
- **Zero Third-Party Dependencies**: Pure Swift 5 + a single C target (`CMacEverything`) using Apple system frameworks only.
- **Project Layout**:
  - `Sources/CMacEverything` — 64B NEON search, fused scoring, whole-word matching, prefetching, `getattrlistbulk`, SWAR/SplitMix64 hash, vectorized validation
  - `Sources/MacEverythingCore` — Scanner, SoA index, compiled `PinyinTable`, query parser, O(N) bucket-sort searcher, FSEvents updater, `F_NOCACHE` persistence, `FrecencyStore`
  - `Sources/MacEverythingApp` — AppKit panel, `SearchField` syntax highlighter & Ghost overlay, `PreviewPane`, `LocalIPCServer`, `MCPConfigManager`, `DeveloperActions`, `SavedSearches`, Settings, `AITopics/`
  - `Sources/maceverything-mcp` — Standalone zero-dependency MCP stdio proxy bundled in `Everything.app` as `everything-mcp`
  - `Sources/maceverything-cli` — CLI scanner, query tester, and single/multi-volume benchmark tool

Deep-dive docs: [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md) · [`docs/AI_TOPICS.md`](./docs/AI_TOPICS.md) · [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) · [`AGENTS.md`](./AGENTS.md).

---

## Design Inspirations, Advantages & Acknowledgments

Everything stands on the shoulders of **two remarkable open-source projects**, combining the ultra-compact native architecture of the first with the power-user & AI-agent workflow ideas of the second — while avoiding heavy memory bloat:

| Reference Project | What Inspired Us | How Everything Goes Further |
| --- | --- | --- |
| [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find)<br>by Lin Zhihuang (MIT) | Compact ~47 B/entry SoA index, `getattrlistbulk` scanning, APFS dual-device & FSEvents live syncing, native AppKit foundation | **2×–14× faster** hot search (64B NEON + fused C scoring + O(N) bucket sort + SWAR/SplitMix64 hash), **25×–28× faster** cold Pinyin first-search (compiled 20,992-Han table), explicit Asc/Desc sorting (including empty query), lazy Preview Pane (`⌘P`), Frecency ranking, `⌘T`/`⌘E`/`⌘D` actions, 4 more AI platforms (Antigravity, Harness, Cursor, OpenCode), and Codex/Antigravity reliability fixes |
| [**joshua-wu/MacEverything**](https://github.com/joshua-wu/MacEverything) | Everything-style filters (`depth:`, `len:`, `parent:`, `ww:`, `wfn:`), live syntax highlighting + Ghost autocomplete, `F_NOCACHE` persistence, `__builtin_prefetch`, Unix Socket IPC + local MCP Server | Preserves **~47 B/entry RAM** (~17 MB for 360K files) instead of GB-scale in-memory Trigram inverted indices; preserves **single-file atomic persistence** (`UUID` + `O_EXCL` + vectorized integrity check) instead of multi-file WAL; extends MCP with **AI conversation search/read tools** and **one-click Settings client configuration** |

- **License**: Released under the [**MIT License**](./LICENSE) (`Copyright (c) 2026 Betsy (mali20040111)` & `Copyright (c) 2026 Lin Zhihuang`).
- **Maintained by**: **Betsy ([@mali20040111](https://github.com/mali20040111))** together with **Antigravity**.

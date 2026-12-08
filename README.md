# Oil Find Turbo — Ultra-Fast Native macOS File & AI Topic Search (`v1.0.0`)

<p align="center">
  <img src="./assets/readme/hero.en.svg" width="100%" alt="Oil Find Turbo: Everything, for the Mac. Press ⇧⌘F and results appear as you type.">
</p>

<p align="center">
  <a href="https://github.com/mali20040111/oil-find-turbo/releases/latest"><b>Download v1.0.0</b></a>
  &nbsp;·&nbsp;
  <a href="./README.zh-CN.md">简体中文</a>
  &nbsp;·&nbsp;
  <a href="#inspirations--what-makes-oil-find-turbo-different">References &amp; Advantages</a>
  &nbsp;·&nbsp;
  <a href="#benchmarks">Benchmarks</a>
  &nbsp;·&nbsp;
  <a href="#download--build">Install</a>
</p>

> **Open-Source Attribution, References & License**
> **Oil Find Turbo** is an independent, open-source macOS project distributed under the **MIT License** (see [`LICENSE`](./LICENSE)).
> It stands on the shoulders of **two outstanding open-source projects**:
> 1. [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find) by **Lin Zhihuang** (MIT License) — primary codebase foundation (compact Structure-of-Arrays index, `getattrlistbulk` scanning, FSEvents incremental updater, AppKit shell, and initial AI Topics framework).
> 2. [**joshua-wu/MacEverything**](https://github.com/joshua-wu/MacEverything) — architectural & UX inspiration for Everything-style extended filters (`depth:`, `len:`, `parent:`, `ww:`, `wfn:`), real-time search syntax highlighting + inline Ghost autocomplete, `F_NOCACHE` index persistence, `__builtin_prefetch` candidate prefetching, and local Unix Socket IPC + built-in MCP Server integration.

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/search-en-dark.png">
  <img src="./assets/readme/search-en-light.png" width="100%" alt="Oil Find Turbo v1.0.0 search panel with syntax highlighting, Turbo accent bar selection, 3-zone balanced footer, and built-in Preview Pane">
</picture>
</p>

Oil Find Turbo is a native macOS (Apple Silicon, macOS 14+) file and local AI conversation search tool inspired by Everything on Windows: it maintains a compact in-memory Structure-of-Arrays (SoA) index (~47 bytes/entry) directly on disk without relying on Spotlight. Press `⇧⌘F` to summon the panel, see results on every keystroke, preview files & AI conversations side by side, and expose your local index safely to AI agents via built-in MCP.

---

## Inspirations & What Makes Oil Find Turbo Different

### Why Combine Ideas from Both Repositories?
| Reference Repository | What We Adopted / Built Upon | What Oil Find Turbo Improves Further |
| --- | --- | --- |
| [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find) | Compact SoA memory layout (~47 B/entry), `getattrlistbulk` scanner, APFS dual-device & FSEvents live updater, native AppKit speed | **2×–14× faster** hot search (64B NEON + fused C scoring + O(N) bucket sort + SWAR/SplitMix64 hash), **25×–28× faster** cold-start Pinyin first-search (compiled 20,992-Han table), redesigned Turbo UI (recessed search well, accent selection bar, balanced 3-zone footer), lazy Preview Pane (`⌘P`), Frecency ranking, `⌘T`/`⌘E`/`⌘D` shortcuts, 4 additional AI platforms (Antigravity, Harness, Cursor, OpenCode), and Codex/Antigravity bug fixes |
| [**joshua-wu/MacEverything**](https://github.com/joshua-wu/MacEverything) | Everything-style extended filters (`depth:`, `len:`, `parent:`, `ww:`, `wfn:`), real-time syntax highlighting & Ghost autocomplete, `F_NOCACHE` writes, `__builtin_prefetch`, local Unix Socket IPC + built-in MCP server | Keeps **~47 B/entry RAM** (~17 MB for 359K files) instead of GB-scale in-memory Trigram inverted indices; keeps **single-file atomic persistence** (`UUID` + `O_EXCL` + vectorized integrity check) instead of complex multi-file WAL; adds **one-click MCP client setup** in Settings (Claude Code, Claude Desktop, Codex, Antigravity, Cursor, OpenCode) plus **AI Topics MCP tools** (`search_ai_topics`, `read_ai_topic`) |

### Side-by-Side Feature Matrix

| Area | Upstream `oil-oil/oil-find` | **Oil Find Turbo (`v1.0.0`)** |
| --- | --- | --- |
| Search & Hash Engine | 16B NEON scan + comparison sort + FNV-1a hash | **64B unrolled NEON + single-pass fused C scan/score + O(N) bucket sort + `ScratchPool` + SWAR/SplitMix64 prefetched hash + compiled Pinyin table** (**2×–14× faster** hot queries, **25×–28× faster** cold Pinyin first-search, same ~47 B/entry RAM) |
| Persistence & Cold Load | Mapped read + `memcpy`; PID temp file; runtime Pinyin init | **Direct read into mutable columns, `F_NOCACHE` writes, UUID `O_EXCL` atomic saves, vectorized index validation**, zero-init search path |
| Search UX & Filters | Plain text input; standard filters | **Real-time syntax highlighting + Ghost autocomplete (`Tab` / `→`)**, plus **`depth:`**, **`len:`**, **`parent:`**, **`ww:`/`wholeword:`**, **`wfn:`/`wholefilename:`**, and `size:>=`/`<=` |
| Multi-Volume & UI Merge | Swift heap merge; heavy merge work on huge result sets | **Raw-pointer run-copying merge**, plus main-thread O(N²) and 180K-dictionary bottleneck fixes |
| Preview | System Quick Look (`Space` / `⌘Y`) | Enhanced Quick Look (multi-select & empty-field Space) + **Built-in Right-Hand Hybrid Preview Pane (`⌘P`, lazy-created on first use)** (images, PDFs, syntax-highlighted code/Markdown/configs, folders, archives, AI topics) |
| Ranking | Filename match quality + recency/depth weights | **Adds `FrecencyStore`** to boost frequently & recently opened files with smooth time decay |
| Developer Actions | Open, Reveal, Copy, Trash | **Adds `⌘T` Open in Terminal, `⌘E` Open in Editor, `⌘D` Saved Queries** |
| Local AI Topics | Claude Code, Codex, WorkBuddy | **Adds Antigravity, DeepSeek Harness, Cursor & OpenCode**, plus **platform group view** (single/double-click to browse), **strict presence visibility** (uninstalled tools stay hidden), archived topic search, Pinyin matching, `dm:` filtering, and subagent/deletion fixes |
| Built-in Local MCP | None | **Bundled `oilfind-mcp` stdio server** over owner-only (`0600`) Unix Domain Socket exposing `search_files`, `recent_files`, `index_status`, `search_ai_topics`, `read_ai_topic` + one-click client setup in Settings |
| Index Scope | 4 standard scope toggles | **Adds one-click "Everything Full-Disk Mode"** plus toggles for `CoreServices/Applications`, Trash/Caches, and mounted `.dmg` images; improved Unicode folding & symlink `.app` handling |
| Visual Identity & Layout | Minimal popover chrome; right-packed footer | **Distinctive Turbo UI**: top accent rim, recessed search capsule with `TURBO` badge, pill filter/sort chips, 3pt left accent bar on selected rows, and a **3-zone balanced FooterBar** (live status dot left, centered keycaps, divided utilities right) |
| Updates & Local Install | Daily upstream update checks | **Upstream auto-update check disabled** to avoid overwriting local builds; `scripts/install.sh` **cleans destination bundles before `ditto` (preserving strict code signatures) and auto-cleans `build/` & LaunchServices duplicates** |

---

## Key Enhancements in This Fork

### 1. Core Search & Hash Engine Optimizations
- **64-Byte Unrolled ARM64 NEON & Single-Op Folding** (`Sources/COilFind/coilfind.c`): Unrolls `sift_find` to 64 bytes/iteration and folds ASCII case-insensitively with a single `vorrq_u8(v, 0x20)` (zero folding for non-letter bytes).
- **Exponential Gallop + Binary Search on `nameOff[]`**: Avoids linearly scanning megabytes of offset entries for sparse matches.
- **Single-Pass Fused C Routines**: Adds `sift_scan_score_name`, `sift_filter_score_entries`, `sift_mark_descendant_dirs`, and `sift_recent_chunk` to score directly from the matched offset and emit score histograms in one pass.
- **O(N) Bucket Sort & Histogram Top-5000**: Replaces per-chunk comparison sorts and single-threaded heap merges with a 4096-bucket counting sort (parallel scatter for large hit sets) and histogram-guided Top-5000 cutoff.
- **Zero-Churn `ScratchPool` & Parallel Paths**: Reuses worker scratch buffers across queries, parallelizes empty-query `recent()`, routes anchored regex prefixes (`^IMG_\d+`) through the SIMD driver, and accelerates `MultiSearcher` with raw-pointer run copying.
- **SWAR + SplitMix64 Prefetched Hash & Candidate Prefetch**: Fixes FNV-1a top-bit collisions under linear probing, adds 16-slot software prefetching to `sift_build_hash`, and prefetches upcoming entries (`__builtin_prefetch`) in `sift_scan_candidates` and `sift_score_name_batch`.
- **25×–28× Faster Cold-Start Pinyin Search & Direct Index Load** (`Sources/OilFindCore/PinyinTable.swift`, `IndexStore+Persistence.swift`): Eliminates ~225 ms runtime `CFStringTransform` startup cost by reading stored index Pinyin keys directly during search and compiling the 20,992-Han reading table into the binary; persists indexes with `F_NOCACHE` + `UUID`/`O_EXCL` atomic temp files and loads directly into mutable SoA buffers with vectorized integrity checks (see [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md)).

### 2. Workflow & Feature Additions
- **Search Bar Syntax Highlighting & Ghost Autocomplete** (`Sources/OilFindApp/SearchField.swift`): Real-time Undo-safe syntax coloring (purple filters, blue values, orange quotes, red operators) and inline Ghost suggestions from saved searches, history, and filter keywords (`Tab` or end-of-line `→` to accept).
- **Extended Everything-Style Filters** (`Sources/OilFindCore/Query.swift`, `Searcher.swift`): Adds `depth:` (directory depth), `len:` (filename byte length), `parent:` (direct parent folder), `ww:` / `wholeword:` (ASCII word boundary match), `wfn:` / `wholefilename:` (exact filename match), and inclusive `size:>=` / `size:<=` operators.
- **Built-in Hybrid Preview Pane (`⌘P`)** (`Sources/OilFindApp/PreviewPane.swift`): Lazy-instantiated on first use; live previews for images (with pixel dimensions), PDFs (first page + page count), syntax-highlighted code/Markdown/configs, folders, ZIP/TAR archive contents, Quick Look thumbnails, and AI conversation transcripts.
- **Frecency Boost** (`Sources/OilFindCore/FrecencyStore.swift`, `SearchPresentation.swift`): Boosts frequently and recently opened paths using half-life decay while reordering only the top 300 prefix without copying the tail.
- **Developer Shortcuts** (`Sources/OilFindApp/DeveloperActions.swift`): `⌘T` opens the folder in Terminal (auto-detecting Ghostty, Warp, iTerm2, Terminal); `⌘E` opens selected items in an editor (Antigravity, Cursor, VS Code, Zed, Windsurf, Xcode).
- **Saved Searches (`⌘D`)** (`Sources/OilFindApp/SavedSearches.swift`): Pin/unpin frequent queries into the search field's history menu.
- **Expanded Local AI Topic Importers & Platform View** (`Sources/OilFindApp/AITopics/`): Supports **Claude Code, Codex, WorkBuddy, Antigravity, DeepSeek Harness, Cursor, and OpenCode**; displays a clean platform list when the AI Topics tab is empty (single-click, double-click, `↵`, or `→` to browse conversations; `←` / `Esc` to go back); strictly hides uninstalled platforms with zero cached topics; prevents Codex deleted threads and Antigravity internal subagents from being resurrected.
- **Built-in Local MCP Server (`oilfind-mcp`)** (`Sources/OilFindApp/LocalIPCServer.swift`, `MCPConfigManager.swift`, `Sources/oilfind-mcp/`): Exposes `search_files`, `recent_files`, `index_status`, `search_ai_topics`, and `read_ai_topic` over an owner-only (`0600`) Unix Domain Socket (`~/Library/Application Support/Oil Find/ipc.sock`) with one-click setup in Settings for detected clients (Claude Code, Claude Desktop, Codex, Antigravity, Cursor, OpenCode).
- **Expanded Index Scopes & Live FDA Sync**: Adds one-click "Everything Full-Disk Mode", `/System/Library/CoreServices/Applications`, Trash/Caches, and mounted `.dmg` toggles, plus automatic Full Disk Access permission re-check when invoking the panel.

---

## Benchmarks

Measured on the same **Apple M4 (10-core)** using `oilfind-cli` Release builds (single-volume: real 344K-entry index; multi-volume: 344K startup + two 1M external drives = 2.34M entries; 20 runs each; memory stays unchanged at **~47 bytes/entry**):

### Single Volume (~344K real entries)
| Workload | Upstream (median / p95) | This Fork (median / p95) | Speedup |
| --- | ---: | ---: | ---: |
| `buildHash` | 53.59 ms | **7.45 ms** | **7.2×** |
| `a` (180K hits) | 13.43 / 19.99 ms | **1.32 / 1.59 ms** | **10.2×** |
| `e` (64K hits) | 5.19 / 6.45 ms | **1.32 / 1.51 ms** | **3.9×** |
| `re` (12.5K hits) | 0.98 / 1.11 ms | **0.28 / 0.37 ms** | **3.5×** |
| `kind:image` (8K hits) | 0.28 / 0.28 ms | **0.11 / 0.12 ms** | **2.7×** |
| `regex:^IMG_\d+` | 1.32 / 1.34 ms | **0.09 / 0.11 ms** | **14.2×** |
| `(empty)` recent | 0.53 / 0.59 ms | **0.24 / 0.27 ms** | **2.2×** |
| `typing readme` | 3.61 / 3.72 ms | **1.58 / 2.38 ms** | **2.3×** |

### Multi-Volume (2.34M entries)
| Workload | Upstream (median / p95) | This Fork (median / p95) | Speedup |
| --- | ---: | ---: | ---: |
| `a` (184K hits) | 18.66 / 19.52 ms | **1.74 / 2.01 ms** | **10.7×** |
| `kind:image` (108K hits) | 6.76 / 6.94 ms | **0.77 / 0.87 ms** | **8.8×** |
| `item` (2.00M hits) | 24.10 / 24.69 ms | **7.34 / 7.56 ms** | **3.3×** |
| `readme` (2.4K hits) | 0.90 / 1.03 ms | **0.48 / 0.65 ms** | **1.9×** |

### Cold-Start First Search (~359K real entries, fresh process per run)
| Workload | Before Cold-Load Opt (P50) | After (P50) | Speedup |
| --- | ---: | ---: | ---: |
| First search `wd` | 232.54 ms | **8.22 ms** | **28.3×** |
| First search `file:wd` | 232.97 ms | **8.69 ms** | **26.8×** |
| First search `wd ext:md` | 233.77 ms | **8.43 ms** | **27.7×** |
| `IndexStore.load` alone (31 pairs) | 2.10 ms | **1.89 ms** | **1.11×** |
| Debug panel snapshot `wd` (incl. AppKit + PNG) | 558.89 ms | **298.53 ms** | **1.87×** |

Full cold-load methodology and repeatable script: [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) & [`Tests/Scripts/benchmark_cold_load.py`](./Tests/Scripts/benchmark_cold_load.py).

---

## Search Syntax & Keyboard Shortcuts

### Search Syntax
| Input | Meaning |
| --- | --- |
| `wd`, `wendang` | Pinyin initials or full pinyin (filenames and AI topic titles) |
| `foo bar` / `foo \| bar` | Contains both (AND) / contains either (OR) |
| `readme !node_modules` | Exclude matching names or ancestor folders |
| `*.png` / `~/Desktop/ png` | Wildcards / restrict to directory subtree |
| `ext:pdf,docx` / `noext:` | By extension / files without an extension |
| `kind:image` / `file:` / `folder:` | Filter by kind (`folder`, `app`, `doc`, `image`, `video`, `audio`, `code`, `archive`) |
| `size:>=10mb` / `dm:today` | Filter by size (`>`, `>=`, `<`, `<=`, `..`) / modification date (`dm:7d`, `dm:week`, `dm:2026-10-01`) |
| `depth:<=3` / `len:>20` | **Filter by directory depth / filename byte length** (added in this fork) |
| `parent:Sources` | **Match direct parent directory name** (added in this fork) |
| `ww:test` / `wfn:Package.swift` | **Whole-word match (`wholeword:`) / exact filename match (`wholefilename:`)** (added in this fork) |
| `regex:^IMG_\d+` / `case:README` | Regular expression / case-sensitive match |

### Keyboard Shortcuts
| Key | Action |
| --- | --- |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>F</kbd> | Toggle search panel (configurable in Settings) |
| <kbd>Return</kbd> / <kbd>⌘</kbd><kbd>Return</kbd> | Open / Reveal in Finder |
| <kbd>⌘</kbd><kbd>P</kbd> | **Toggle built-in Preview Pane** (added in this fork) |
| <kbd>⌘</kbd><kbd>T</kbd> / <kbd>⌘</kbd><kbd>E</kbd> | **Open folder in Terminal / Open in Editor** (added in this fork) |
| <kbd>⌘</kbd><kbd>D</kbd> | **Bookmark / unbookmark current query** (added in this fork) |
| <kbd>Space</kbd> / <kbd>⌘</kbd><kbd>Y</kbd> | Quick Look preview (supports multi-select & empty-field Space) |
| <kbd>⌘</kbd><kbd>C</kbd> / <kbd>⌥</kbd><kbd>⌘</kbd><kbd>C</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>C</kbd> | Copy file(s) / Copy path(s) / Copy name(s) |
| <kbd>⌘</kbd><kbd>⌫</kbd> | Move to Trash (supports Shift multi-select batch trash) |
| <kbd>Tab</kbd> / <kbd>→</kbd> (end of line) | **Accept Ghost autocomplete suggestion**; otherwise `Tab` cycles filters |
| <kbd>Click</kbd> / <kbd>↵</kbd> / <kbd>→</kbd> / <kbd>←</kbd> | **Browse AI Topics by platform** (enter / go back) |
| <kbd>⌘</kbd><kbd>1</kbd>…<kbd>9</kbd> | Switch file kind or AI Topics filter |
| <kbd>⌘</kbd><kbd>K</kbd> / <kbd>⌘</kbd><kbd>/</kbd> | Clear search / Syntax reference |

---

## Download & Build

### Option 1: Download Prebuilt Release (Recommended)
1. Download the latest `Oil-Find-*-arm64.dmg` (open and drag `Oil Find.app` into `Applications`) or `.zip` from [**Releases**](https://github.com/mali20040111/oil-find-turbo/releases/latest).
2. Because this personal fork build uses ad-hoc signing (not Apple-notarized), clear the quarantine attribute once if macOS warns on first launch:
   ```sh
   xattr -cr "/Applications/Oil Find.app"
   ```
   Then launch Oil Find and press `⇧⌘F`.

### Option 2: Build from Source
Requires **macOS 14+**, **Apple silicon**, and **Xcode Command Line Tools** (full Xcode is not required to build or install; full Xcode is only needed to run `swift test`):

```sh
git clone https://github.com/mali20040111/oil-find-turbo.git
cd oil-find-turbo
scripts/install.sh     # builds Release, installs /Applications/Oil Find.app, and cleans build/
```

- **Keep Full Disk Access across rebuilds**: By default, local builds use ad-hoc signing so macOS may re-prompt for Full Disk Access after rebuilding. Run `scripts/create-signing-cert.sh` once to create a local self-signed certificate that preserves permissions across `scripts/install.sh` updates.
- **Run benchmarks**:
  ```sh
  .build/release/oilfind-cli bench --db "$HOME/Library/Application Support/Oil Find/index.oilfind"
  .build/release/oilfind-cli multi-bench --db "$HOME/Library/Application Support/Oil Find/index.oilfind"
  ```
- **Uninstall**: Quit Oil Find and delete `/Applications/Oil Find.app` and `~/Library/Application Support/Oil Find`.

---

## Privacy & Limits

- **100% Local**: File indexes, frecency history, local AI topic indexes (Claude Code, Codex, WorkBuddy, Antigravity, DeepSeek Harness, Cursor, OpenCode), and the owner-only (`0600`) local MCP Unix socket all stay strictly on your Mac in `~/Library/Application Support/Oil Find/` with zero uploads. Upstream update checks are disabled in this fork.
- **Limits**: Apple silicon and macOS 14+ only; network volumes are not indexed; external drives are searched while connected.

## Project Layout

| Folder | Contents |
| --- | --- |
| `Sources/COilFind` | C: 64B NEON search, fused scoring, `getattrlistbulk` reads, SWAR hash, Bloom filter |
| `Sources/OilFindCore` | Scanner, SoA index, query parser, O(N) bucket-sort searcher, FSEvents updater, persistence, `FrecencyStore` |
| `Sources/OilFindApp` | AppKit UI, `PreviewPane`, `SearchField` highlighter/ghost, `LocalIPCServer`, `MCPConfigManager`, `DeveloperActions`, `SavedSearches`, Settings, and `AITopics/` |
| `Sources/OilFind` | App entry point |
| `Sources/oilfind-mcp` | Standalone zero-dependency MCP stdio server bundled inside `Oil Find.app` |
| `Sources/oilfind-cli` | CLI scanner, query tester, and single/multi-volume benchmark tool |

See [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md), [docs/AI_TOPICS.md](./docs/AI_TOPICS.md), [docs/LOAD_PERFORMANCE.md](./docs/LOAD_PERFORMANCE.md), and [AGENTS.md](./AGENTS.md) for architecture and development conventions.

## License & Credits

- Licensed under the [**MIT License**](./LICENSE) (`Copyright (c) 2026 Lin Zhihuang`).
- **Primary Upstream Foundation**: Huge thanks to **Lin Zhihuang ([@oil-oil](https://github.com/oil-oil))** for creating and open-sourcing [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find).
- **Feature & Architecture Reference**: Thanks to **[@joshua-wu](https://github.com/joshua-wu)** for [**MacEverything**](https://github.com/joshua-wu/MacEverything), which inspired our extended Everything filters, syntax highlighting/Ghost autocomplete, `F_NOCACHE`/prefetch tuning, and built-in local MCP integration.
- **Maintainer & Co-author**: Built and maintained by **Betsy ([@mali20040111](https://github.com/mali20040111))** together with **Antigravity**.

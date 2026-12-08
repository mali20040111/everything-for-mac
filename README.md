# Oil Find Turbo — Performance & Workflow Fork of Oil Find

<p align="center">
  <img src="./assets/readme/hero.en.svg" width="100%" alt="Oil Find: Everything, for the Mac. Press ⇧⌘F and results appear as you type.">
</p>

<p align="center">
  <a href="https://github.com/mali20040111/oil-find-turbo/releases/latest"><b>Download Release</b></a>
  &nbsp;·&nbsp;
  <a href="./README.zh-CN.md">简体中文</a>
  &nbsp;·&nbsp;
  <a href="#upstream-vs-this-fork">What's Different</a>
  &nbsp;·&nbsp;
  <a href="#benchmarks">Benchmarks</a>
  &nbsp;·&nbsp;
  <a href="#download--build">Install</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/oil-oil/oil-find">Upstream</a>
</p>

> **Upstream Attribution & License**
> This repository is a personal fork (`custom/optimize`) of [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find) by **Lin Zhihuang**, distributed under the original **MIT License** (see [`LICENSE`](./LICENSE)).
> It is built strictly from the open-source codebase, adding low-level C/NEON/O(N) search optimizations, a built-in hybrid preview pane, frecency ranking, developer shortcuts, expanded index scopes, and additional local AI conversation importers. The `main` branch stays clean for tracking upstream.

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/search-en-dark.png">
  <img src="./assets/readme/search-en-light.png" width="100%" alt="Oil Find optimized fork search panel with live search results on the left and syntax-highlighted Preview Pane on the right">
</picture>
</p>

Oil Find is a native macOS file and local AI conversation search tool inspired by Everything on Windows: it maintains a compact in-memory Structure-of-Arrays (SoA) index directly on disk without relying on Spotlight. Press `⇧⌘F` to bring up the panel, see results on every keystroke, and track filesystem changes live via FSEvents.

---

## Upstream vs. This Fork

| Area | Upstream Open-Source (`oil-oil/oil-find`) | This Fork (`custom/optimize`) |
| --- | --- | --- |
| Search & Hash Engine | 16B NEON scan + comparison sort + FNV-1a hash | **64B unrolled NEON + single-pass fused C scan/score + O(N) bucket sort + `ScratchPool` + SWAR/SplitMix64 prefetched hash** (**2×–14× faster** on hot queries, same ~47 B/entry RAM) |
| Multi-Volume & UI Merge | Swift heap merge; heavy merge work on huge result sets | **Raw-pointer run-copying merge**, plus main-thread O(N²) and 180K-dictionary bottleneck fixes |
| Preview | System Quick Look (`Space` / `⌘Y`) | Enhanced Quick Look (multi-select & empty-field Space) + **Built-in Right-Hand Hybrid Preview Pane (`⌘P`)** (images, PDFs, syntax-highlighted code/Markdown/configs, folders, archives, AI topics) |
| Ranking | Filename match quality + recency/depth weights | **Adds `FrecencyStore`** to boost frequently & recently opened files with smooth time decay |
| Developer Actions | Open, Reveal, Copy, Trash | **Adds `⌘T` Open in Terminal, `⌘E` Open in Editor, `⌘D` Saved Queries** |
| Local AI Topics | Claude Code, Codex, WorkBuddy | **Adds Antigravity & DeepSeek Harness**, plus archived topic search, Pinyin title matching, `dm:` date filtering, and transcript preview |
| Index Scope | 4 standard scope toggles | **Adds one-click "Everything Full-Disk Mode"** plus toggles for `CoreServices/Applications`, Trash/Caches, and mounted `.dmg` images; improved Unicode folding & symlink `.app` handling |
| Updates & Local Install | Daily upstream update checks | **Upstream auto-update check disabled** to avoid overwriting local builds; `scripts/install.sh` **auto-cleans `build/` and LaunchServices duplicates** |

---

## Key Enhancements in This Fork

### 1. Core Search & Hash Engine Optimizations
- **64-Byte Unrolled ARM64 NEON & Single-Op Folding** (`Sources/COilFind/coilfind.c`): Unrolls `sift_find` to 64 bytes/iteration and folds ASCII case-insensitively with a single `vorrq_u8(v, 0x20)` (zero folding for non-letter bytes).
- **Exponential Gallop + Binary Search on `nameOff[]`**: Avoids linearly scanning megabytes of offset entries for sparse matches.
- **Single-Pass Fused C Routines**: Adds `sift_scan_score_name`, `sift_filter_score_entries`, `sift_mark_descendant_dirs`, and `sift_recent_chunk` to score directly from the matched offset and emit score histograms in one pass.
- **O(N) Bucket Sort & Histogram Top-5000**: Replaces per-chunk comparison sorts and single-threaded heap merges with a 4096-bucket counting sort (parallel scatter for large hit sets) and histogram-guided Top-5000 cutoff.
- **Zero-Churn `ScratchPool` & Parallel Paths**: Reuses worker scratch buffers across queries, parallelizes empty-query `recent()`, routes anchored regex prefixes (`^IMG_\d+`) through the SIMD driver, and accelerates `MultiSearcher` with raw-pointer run copying.
- **SWAR + SplitMix64 Prefetched Hash**: Fixes FNV-1a top-bit collisions under linear probing and adds 16-slot software prefetching to `sift_build_hash`.

### 2. Workflow & Feature Additions
- **Built-in Hybrid Preview Pane (`⌘P`)** (`Sources/OilFindApp/PreviewPane.swift`): Live previews for images (with pixel dimensions), PDFs (first page + page count), syntax-highlighted code/Markdown/configs, folders, ZIP/TAR archive contents, Quick Look thumbnails, and AI conversation transcripts.
- **Frecency Boost** (`Sources/OilFindCore/FrecencyStore.swift`, `SearchPresentation.swift`): Boosts frequently and recently opened paths using half-life decay while reordering only the top 300 prefix without copying the tail.
- **Developer Shortcuts** (`Sources/OilFindApp/DeveloperActions.swift`): `⌘T` opens the folder in Terminal (auto-detecting Ghostty, Warp, iTerm2, Terminal); `⌘E` opens selected items in an editor (Antigravity, Cursor, VS Code, Zed, Windsurf, Xcode).
- **Saved Searches (`⌘D`)** (`Sources/OilFindApp/SavedSearches.swift`): Pin/unpin frequent queries into the search field's history menu.
- **Expanded Local AI Topic Importers** (`Sources/OilFindApp/AITopics/`): Adds `AntigravityTopicImporter` and `HarnessTopicImporter` (DeepSeek Harness), archived topic toggle, Pinyin title matching, `dm:` date filtering, allocation-free `grams` hex encoding, cached `ISO8601DateFormatter`, and safe handling of half-written JSONL lines.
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
| `size:>10mb` / `dm:today` | Filter by size / modification date (`dm:7d`, `dm:week`, `dm:2026-10-01`) |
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
| <kbd>Tab</kbd> / <kbd>⌘</kbd><kbd>1</kbd>…<kbd>9</kbd> | Switch file kind or AI Topics filter |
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

- **100% Local**: File indexes, frecency history, and local AI topic indexes (Claude Code, Codex, WorkBuddy, Antigravity, DeepSeek Harness) are stored strictly in `~/Library/Application Support/Oil Find/` with zero uploads. Upstream update checks are disabled in this fork.
- **Limits**: Apple silicon and macOS 14+ only; network volumes are not indexed; external drives are searched while connected.

## Project Layout

| Folder | Contents |
| --- | --- |
| `Sources/COilFind` | C: 64B NEON search, fused scoring, `getattrlistbulk` reads, SWAR hash, Bloom filter |
| `Sources/OilFindCore` | Scanner, SoA index, query parser, O(N) bucket-sort searcher, FSEvents updater, persistence, `FrecencyStore` |
| `Sources/OilFindApp` | AppKit UI, `PreviewPane`, `DeveloperActions`, `SavedSearches`, Settings, and `AITopics/` |
| `Sources/OilFind` | App entry point |
| `Sources/oilfind-cli` | CLI scanner, query tester, and single/multi-volume benchmark tool |

See [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md), [docs/AI_TOPICS.md](./docs/AI_TOPICS.md), and [AGENTS.md](./AGENTS.md) for architecture and development conventions.

## License & Credits

- Licensed under the [**MIT License**](./LICENSE) (`Copyright (c) 2026 Lin Zhihuang`).
- **Upstream Author**: Huge thanks to **Lin Zhihuang ([@oil-oil](https://github.com/oil-oil))** for creating and open-sourcing [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find).
- **Fork Maintainer & Co-author**: Maintained and optimized by **Betsy ([@mali20040111](https://github.com/mali20040111))** together with **Antigravity**.

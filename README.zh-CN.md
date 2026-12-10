<div align="center">

# Everything

**面向 Apple Silicon 的亚毫秒级 macOS 原生文件与本地 AI 对话搜索工具。**  
*不依赖 Spotlight · 仅 ~47 字节/条目内存 · 内置预览窗格、Everything 扩展语法、7 大 AI 平台与本地 MCP Server。*

<p>
  <a href="https://github.com/mali20040111/everything-for-mac/releases/latest"><img src="https://img.shields.io/badge/release-v1.0.5-2563eb?style=flat-square" alt="Release v1.0.5"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-111827?style=flat-square" alt="macOS 14+ Apple Silicon">
  <img src="https://img.shields.io/badge/内存占用-~47%20B%2F条目-059669?style=flat-square" alt="~47 字节/条目内存">
  <img src="https://img.shields.io/badge/MCP-内置本地服务-7c3aed?style=flat-square" alt="内置本地 MCP Server">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-4b5563?style=flat-square" alt="MIT License"></a>
</p>

<p>
  <a href="https://github.com/mali20040111/everything-for-mac/releases/latest"><b>下载 v1.0.5</b></a>
  &nbsp;·&nbsp;
  <a href="./README.md">English</a>
  &nbsp;·&nbsp;
  <a href="#核心亮点">核心亮点</a>
  &nbsp;·&nbsp;
  <a href="#实测性能数据">实测性能</a>
  &nbsp;·&nbsp;
  <a href="#内置本地-mcp-server">MCP 服务</a>
  &nbsp;·&nbsp;
  <a href="#安装与源码构建">安装构建</a>
</p>

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/search-zh-dark.png">
  <img src="./assets/readme/search-zh-light.png" width="100%" alt="Everything 搜索面板：实时语法高亮、极速搜索结果与右侧内置混合预览窗格">
</picture>

</div>

---

## 项目简介

**Everything** 为 Apple 芯片 Mac 带来媲美 Windows Everything 的击键即现文件检索体验，并深度融合现代开发者与本地 AI Agent 工作流。

无需 Spotlight 索引——它通过 `getattrlistbulk` 直接扫描磁盘，将百万级文件名压入极致紧凑的 **SoA（Structure-of-Arrays）** 内存结构（**~47 字节/条目**，36 万文件仅占 ~17 MB），依托 **FSEvents** 毫秒级同步磁盘变动，支持右侧实时预览代码/图片/PDF/AI 对话，并内置 **本地 MCP Server** 让外部 AI 编程助手直接秒查你的本地文件与历史对话。

---

## 核心亮点

### 1. 亚毫秒级检索 & 冷启动拼音首查 28× 提速
- **ARM64 NEON 64B 展开引擎**（`Sources/CMacEverything/cmaceverything.c`）：单指令 ASCII 大小写折叠（`vorrq_u8(v, 0x20)`）、`nameOff[]` 指数跳跃+二分定位、候选循环 `__builtin_prefetch` 软件预取，以及覆盖 `ext:`/`noext:`/`size:`/`dm:`/`depth:`/`len:`/`kind:` 的 C 层单遍融合过滤打分。
- **O(N) 桶排序与零分配缓冲池**：4096 桶计数排序 + 紧凑直方图拷贝与大结果集并行归并、`ScratchPool` 跨查询复用、锚定前缀正则（`^IMG_\d+`）走 SIMD 驱动，以及 SWAR + SplitMix64 16 槽预取哈希（哈希表构建提速 7.2×）。
- **冷启动拼音首查提速 25×–28×**：将 20,992 个汉字读音编译为静态表（`PinyinTable.swift`），搜索热路径直接复用索引内已存拼音键，冷启动首次拼音查询 `wd` 从 **232.54 ms 降至 8.22 ms**（详测见 [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md)）。
- **单文件原子持久化**：索引加载直读入可变 SoA 缓冲、落盘启用 `F_NOCACHE` 避免污染系统页缓存、并发保存采用 `UUID` + `O_EXCL` 原子替换并做向量化完整性校验（`sift_validate_index`）。

### 2. 搜索栏实时语法高亮、Ghost 补全与扩展过滤
- **无损 Undo 栈的实时语法高亮**（`Sources/MacEverythingApp/SearchField.swift`）：实时区分着色过滤器（紫）、参数（蓝）、引号短语（橙）与逻辑符（红），不影响 `⌘Z` 撤销。
- **行内 Ghost 灰字补全**：综合收藏查询、历史记录与语法关键字给出行内预测，按 `Tab` 或行尾 `→` 一键采纳。
- **Everything 风格扩展语法**：支持全套分类快捷前缀（`music:`、`audio:`、`video:`、`movie:`、`image:`、`pic:`、`photo:`、`doc:`、`document:`、`app:`、`application:`、`exe:`、`code:`、`archive:`、`zip:`、`dir:`，均支持单独筛选如 `music:` 或内联关键字如 `music:bach`），以及 `file:`、`folder:`、`ext:`、`noext:`、`kind:`、`depth:`、`len:`、`parent:`、`ww:`/`wholeword:`、`wfn:`/`wholefilename:`、`size:>=`/`<=`、`dm:`、`regex:`、`case:`、通配符与路径子树。
- **显式正序 / 倒序排序**：排序菜单清晰列出 `名称（A→Z / Z→A）`、`修改时间（从新到旧 / 从旧到新）`、`大小（从大到小 / 从小到大）`，按钮实时显示方向箭头，**空搜索框与关键字检索下均即时生效**。

### 3. 内置混合预览窗格与开发者效率动作
- **按需懒加载混合预览窗格（`⌘P`）**：首次打开时创建，支持**拖动中间分割线自由调节宽度**（双击还原默认比例并自动记忆）；实时预览图片（含尺寸）、PDF（页数与首页）、代码/Markdown/JSON/YAML 语法高亮、文件夹子项、ZIP/TAR 压缩包内容、Quick Look 缩略图与 AI 对话正文。
- **Frecency 常用度置顶（`FrecencyStore`）**：结合打开频次与半衰期衰减自动提升常用目标，仅重排前 300 项前缀，不复制海量尾部结果。
- **开发者快捷键**：`⌘T` 在终端打开所在目录（支持 Ghostty / Warp / iTerm2 / Terminal）；`⌘E` 用编辑器打开选中项（支持 Antigravity / Cursor / VS Code / Zed / Windsurf / Xcode）；`⌘D` 收藏/取消收藏常用查询。
- **灵活索引范围**：内置一键 **Everything 全盘模式**，可按需开启 `CoreServices/Applications`、废纸篓/缓存、依赖目录、包内容以及外置磁盘 / 挂载 `.dmg` 镜像。

### 4. 7 大本地 AI 平台对话检索
- **完整支持**：**Claude Code**（CLI 与桌面端）、**Codex**、**WorkBuddy**、**Antigravity**、**DeepSeek Harness**、**Cursor**、**OpenCode**。
- **平台 → 项目两级目录浏览**：在「AI 话题」标签空查询时先按已安装平台分组，进入平台后通过 SQL `GROUP BY` 按**项目文件夹**（及无项目的「其他对话」）整齐归类——单击、双击、`↵` 或 `→` 逐级进入（`←` / `Esc` 逐级返回）；任意层级直接输入关键字即可即时全文搜索。
- **未安装严格隐藏**：本机未安装且无缓存话题的 AI 工具绝不在设置页、AI 话题页或 MCP 中显示。
- **可靠只读同步与零功耗控制**：支持 Cursor 主键 B-Tree 范围扫描、WAL 安全忙等待重试（屏蔽 `-shm` 自触发循环）、可单独关闭的**实时后台监听**开关与**立即同步**按钮、UTF-8 快速路径拼音标题搜索、`dm:` 日期筛选、归档话题开关，彻底修复 Codex 已删除会话被残留日志复活、Antigravity / OpenCode 内部子代理误导入等问题。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/ai-topics-zh-dark.png">
    <img src="./assets/readme/ai-topics-zh-light.png" width="100%" alt="Everything 本地 AI 话题视图：按平台分组浏览历史对话并实时预览内容">
  </picture>
</p>

### 5. 内置本地 MCP Server（`everything-mcp`）
- 随应用打包的零依赖标准 MCP stdio 服务（`Everything.app/Contents/MacOS/everything-mcp`），通过仅当前用户可读写的 Unix Socket（`0600`，`~/Library/Application Support/Everything/ipc.sock`）通信。
- 设置页提供 **一键客户端配置**（支持 **Claude Code、Claude Desktop、Codex、Antigravity、Cursor、OpenCode**，自动只显示本机已安装客户端）。

---

## 实测性能数据

测试平台：**Apple M4（10 核）**，`maceverything-cli` Release 构建，基于本机真实索引（~359K 条目，常驻数组内存仅 **~47.3 字节/条目**，约 17 MB）：

### 热查询性能 — 单盘（~344K 条目）与多盘（234 万条目）
| 测试项 | 优化前基线（中位数 / p95） | **Everything**（中位数 / p95） | 提速 |
| --- | ---: | ---: | ---: |
| `buildHash`（哈希表构建） | 53.59 ms | **7.45 ms** | **7.2×** |
| `a`（18 万命中） | 13.43 / 19.99 ms | **1.32 / 1.59 ms** | **10.2×** |
| `e`（6.4 万命中） | 5.19 / 6.45 ms | **1.32 / 1.51 ms** | **3.9×** |
| `re`（1.2 万命中） | 0.98 / 1.11 ms | **0.28 / 0.37 ms** | **3.5×** |
| `kind:image`（8 千命中） | 0.28 / 0.28 ms | **0.11 / 0.12 ms** | **2.7×** |
| `regex:^IMG_\d+` | 1.32 / 1.34 ms | **0.09 / 0.11 ms** | **14.2×** |
| 多盘 `a`（234 万条目） | 18.66 / 19.52 ms | **1.74 / 2.01 ms** | **10.7×** |
| 多盘 `kind:image`（234 万条目） | 6.76 / 6.94 ms | **0.77 / 0.87 ms** | **8.8×** |

在 **v1.0.1**（本机 ~36.1 万条目）中，将 `ext:` / `noext:` / `size:` / `dm:` / `depth:` / `len:` 下推至 C 层单遍融合过滤后，过滤查询较 v1.0.0 进一步提速：`dm:7d ext:md` **0.409 → 0.117 ms（3.50×）**、`ext:png` **0.352 → 0.157 ms（2.24×）**；多盘（236 万条目）`item`（200 万命中）降至 **6.57 ms**，`kind:image` 降至 **0.70 ms**（p95 **0.72 ms**）。

### 冷启动首次搜索（~359K 真实条目，每次独立新进程）
| 测试项 | 优化前 P50 | **Everything** P50 | 提速 |
| --- | ---: | ---: | ---: |
| 首次搜索 `wd` | 232.54 ms | **8.22 ms** | **28.3×** |
| 首次搜索 `file:wd` | 232.97 ms | **8.69 ms** | **26.8×** |
| 首次搜索 `wd ext:md` | 233.77 ms | **8.43 ms** | **27.7×** |
| 单独加载 `IndexStore.load`（31 组） | 2.10 ms | **1.89 ms** | **1.11×** |
| 调试面板快照 `wd`（含 AppKit 布局与 PNG） | 558.89 ms | **298.53 ms** | **1.87×** |

完整测试方法与复现脚本见 [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) · [`Tests/Scripts/benchmark_cold_load.py`](./Tests/Scripts/benchmark_cold_load.py)。

---

## 内置本地 MCP Server

让任何本地 AI 编程助手以亚毫秒级速度直接查询你的文件与 AI 历史对话，无需缓慢地反复调用 `find` / `mdfind`。

| MCP 工具 | 能力说明 |
| --- | --- |
| `search_files` | 支持完整 Everything 语法检索本地文件（`ext:`、`depth:`、`parent:`、`ww:`、`wfn:`、`size:`、`dm:`、`regex:`、拼音） |
| `recent_files` | 获取最近修改的文件列表（支持按文件类型过滤） |
| `index_status` | 查看索引条目数、已挂载磁盘源及本机已安装 AI 平台统计 |
| `search_ai_topics` | 全文检索本地 AI 历史对话（支持按平台筛选） |
| `read_ai_topic` | 读取命中 AI 话题的最新消息内容 |

在应用 **设置 → 本地 MCP 服务** 中即可一键为本机已安装的 AI 客户端写入配置，也可手动将命令指向 `/Applications/Everything.app/Contents/MacOS/everything-mcp`。

---

## 搜索语法与快捷键

### 常用搜索语法
| 输入 | 作用 |
| --- | --- |
| `wd`、`wendang` | 拼音首字母或全拼（同时支持文件名与 AI 话题标题） |
| `foo bar` / `foo \| bar` / `!node_modules` | 同时包含（AND） / 包含其一（OR） / 排除名称或上级目录 |
| `*.png` / `~/Desktop/ png` | 通配符 / 限定目录子树 |
| `ext:pdf,docx` / `noext:` | 按扩展名 / 无扩展名文件 |
| `file:` / `folder:` / `dir:` | 仅文件（`file:report`） / 仅文件夹（`folder:src`、`dir:`） |
| `music:` / `video:` / `application:` | 分类快捷前缀（`audio:`、`music:`、`video:`、`movie:`、`image:`、`pic:`、`photo:`、`doc:`、`document:`、`app:`、`application:`、`exe:`、`code:`、`archive:`、`zip:`），支持单独筛选（`music:`）或接关键词（`music:bach`） |
| `kind:code` | 按类型筛选（`folder`、`app`、`doc`、`image`、`video`、`audio`、`code`、`archive`，并支持 `kind:music` 等别名） |
| `size:>=10mb` / `dm:7d` | 按大小（`>`、`>=`、`<`、`<=`、`..`） / 按修改时间（`dm:today`、`dm:week`、`dm:2026-10-01`） |
| `depth:<=3` / `len:>20` | 按目录深度 / 文件名字节长度筛选 |
| `parent:Sources` | 匹配直接父目录名称 |
| `ww:test` / `wfn:Package.swift` | 整词边界匹配（`wholeword:`） / 完整文件名精确匹配（`wholefilename:`） |
| `regex:^IMG_\d+` / `case:README` | 正则表达式 / 区分大小写 |

### 快捷键一览
| 按键 | 作用 |
| --- | --- |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>F</kbd> | 唤起 / 隐藏搜索面板（可在设置中修改） |
| <kbd>Return</kbd> / <kbd>⌘</kbd><kbd>Return</kbd> | 打开 / 在访达中显示 |
| <kbd>⌘</kbd><kbd>P</kbd> | 切换右侧内置混合预览窗格 |
| <kbd>⌘</kbd><kbd>T</kbd> / <kbd>⌘</kbd><kbd>E</kbd> | 在终端打开所在目录 / 在代码编辑器中打开 |
| <kbd>⌘</kbd><kbd>D</kbd> | 收藏 / 取消收藏当前查询 |
| <kbd>Tab</kbd> / 行尾 <kbd>→</kbd> | 采纳 Ghost 灰字补全（无补全时 `Tab` 切换分类） |
| <kbd>单击</kbd> / <kbd>↵</kbd> / <kbd>→</kbd> / <kbd>←</kbd> | 按平台浏览 AI 话题（进入 / 返回） |
| <kbd>空格</kbd> / <kbd>⌘</kbd><kbd>Y</kbd> | Quick Look 预览（支持多选与空框预览） |
| <kbd>⌘</kbd><kbd>C</kbd> / <kbd>⌥</kbd><kbd>⌘</kbd><kbd>C</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>C</kbd> | 拷贝文件 / 拷贝路径 / 拷贝名称 |
| <kbd>⌘</kbd><kbd>⌫</kbd> | 移到废纸篓（支持 `Shift` 多选批量删除） |
| <kbd>⌘</kbd><kbd>1</kbd>…<kbd>9</kbd> / <kbd>⌘</kbd><kbd>K</kbd> / <kbd>⌘</kbd><kbd>/</kbd> / <kbd>⌘</kbd><kbd>Q</kbd> | 切换分类 / 清空搜索 / 打开语法速查 / 退出 Everything |

---

## 安装与源码构建

### 方式一：直接下载预编译 Release（推荐）
1. 前往 [**GitHub Releases**](https://github.com/mali20040111/everything-for-mac/releases/latest) 下载 **`Everything-v1.0.5-arm64.dmg`**（将 `Everything.app` 拖入 `Applications`）或 `.zip`。
2. 本开源版本采用临时签名（未经 Apple 商业公证），首次打开若系统拦截，在终端执行一次：
   ```sh
   xattr -cr "/Applications/Everything.app"
   ```
   随后打开应用按 `⇧⌘F` 即可使用。

### 方式二：从源码编译
需要 **macOS 14+**、**Apple Silicon（M 系列芯片）** 以及 **Xcode Command Line Tools**（仅运行 `swift test` 时需要完整 Xcode）：

```sh
git clone https://github.com/mali20040111/everything-for-mac.git
cd everything-for-mac
scripts/install.sh     # 编译 Release、覆盖安装 /Applications/Everything.app 并自动清理 build/
```

- **跨重编译保留完全磁盘访问权限**：运行一次 `scripts/create-signing-cert.sh` 创建本地自签名证书，后续 `scripts/install.sh` 升级即可自动保留权限。
- **运行单测与性能基准**：
  ```sh
  swift test
  .build/release/maceverything-cli bench --db "$HOME/Library/Application Support/Everything/index.maceverything"
  .build/release/maceverything-cli multi-bench --db "$HOME/Library/Application Support/Everything/index.maceverything"
  ```
- **卸载**：退出应用并删除 `/Applications/Everything.app` 与 `~/Library/Application Support/Everything`。

---

## 架构与隐私

- **纯本地运行、零上传**：文件索引、Frecency 记录、本地 AI 话题索引与 `0600` 本地 MCP Socket 全部只保存在 `~/Library/Application Support/Everything/`；手动「检查更新…」仅读取本仓库的 GitHub Releases API。
- **零第三方依赖**：纯 Swift 5 + 单个 C 目标（`CMacEverything`），只使用 Apple 系统框架。
- **代码目录**：
  - `Sources/CMacEverything` — 64B NEON 搜索、融合打分、整词匹配、预取、`getattrlistbulk`、SWAR/SplitMix64 哈希与向量化校验
  - `Sources/MacEverythingCore` — 扫描、SoA 索引、编译期静态 `PinyinTable`、查询解析、O(N) 桶排序搜索、FSEvents 同步、`F_NOCACHE` 持久化、`FrecencyStore`
  - `Sources/MacEverythingApp` — AppKit 面板、`SearchField` 语法高亮与 Ghost 补全、`PreviewPane`、`LocalIPCServer`、`MCPConfigManager`、`DeveloperActions`、`SavedSearches`、设置与 `AITopics/`
  - `Sources/maceverything-mcp` — 零依赖独立 MCP stdio 服务（随 `Everything.app` 打包签名为 `everything-mcp`）
  - `Sources/maceverything-cli` — 命令行扫描、查询校验与单盘/多盘性能基准工具

更多文档：[`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md) · [`docs/AI_TOPICS.md`](./docs/AI_TOPICS.md) · [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) · [`AGENTS.md`](./AGENTS.md)。

---

## 参考项目、核心优势与致谢

**Everything** 深度吸收了**两个优秀开源项目**的设计精华，在极致轻量的底层架构上融合了现代开发者与 AI Agent 所需的高阶能力，并刻意规避了高内存膨胀方案：

| 参考仓库 | 借鉴与吸收的设计 | Everything 的进一步超越与优势 |
| --- | --- | --- |
| [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find)<br>原作者 Lin Zhihuang（MIT） | 超紧凑 ~47 B/条目 SoA 索引、`getattrlistbulk` 批量扫描、APFS 双设备与 FSEvents 实时同步、原生 AppKit 轻量底座 | **热查询提速 2×–14×**（64B NEON + C 层融合打分 + O(N) 桶排序 + SWAR/SplitMix64 哈希）、**冷启动拼音首查提速 25×–28×**（编译期 20,992 汉字表）、显式正/倒序排序（空搜索框同样生效）、懒加载右侧预览窗格（`⌘P`）、Frecency 常用度置顶、`⌘T`/`⌘E`/`⌘D` 快捷动作、新增 4 个 AI 平台（Antigravity/Harness/Cursor/OpenCode）及 Codex/Antigravity 关键 Bug 修复 |
| [**joshua-wu/MacEverything**](https://github.com/joshua-wu/MacEverything) | `depth:`/`len:`/`parent:`/`ww:`/`wfn:` 扩展过滤语法、实时语法高亮与 Ghost 补全、`F_NOCACHE` 落盘、`__builtin_prefetch` 预取、Unix Socket IPC + 本地 MCP Server | **拒绝引入 GB 级内存 Trigram 倒排索引**，坚持 **~47 B/条目**（36 万文件仅 ~17 MB）；坚持**单文件原子持久化**（`UUID` + `O_EXCL` + 向量化校验）而非复杂多文件 WAL；内置 MCP 除文件搜索外还原生支持 **AI 话题检索/阅读**与**设置页一键客户端配置** |

- **开源协议**：采用 [**MIT License**](./LICENSE)（`Copyright (c) 2026 Betsy (mali20040111)` & `Copyright (c) 2026 Lin Zhihuang`）。
- **维护与协作**：由 **Betsy（[@mali20040111](https://github.com/mali20040111)）** 与 **Antigravity** 共同打造与维护。

# Oil Find Turbo — 面向 Apple 芯片的极速 macOS 文件与 AI 话题搜索工具（`v1.0.0`）

<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="Oil Find Turbo：苹果版的 Everything。按 ⇧⌘F，输入即出结果。">
</p>

<p align="center">
  <a href="https://github.com/mali20040111/oil-find-turbo/releases/latest"><b>下载 v1.0.0</b></a>
  &nbsp;·&nbsp;
  <a href="./README.md">English</a>
  &nbsp;·&nbsp;
  <a href="#参考项目核心改动与优势">参考项目与优势</a>
  &nbsp;·&nbsp;
  <a href="#实测性能对比">性能对比</a>
  &nbsp;·&nbsp;
  <a href="#下载安装与从源码构建">构建安装</a>
</p>

> **开源声明、参考仓库与致谢**
> **Oil Find Turbo** 是基于 **MIT 许可证**（见 [`LICENSE`](./LICENSE)）独立维护与发布的开源 macOS 应用。
> 本项目深度吸收并融合了**两个优秀开源仓库**的精华，同时针对底层性能、内存占用、界面体验与本地 AI 工作流进行了全面重构：
> 1. [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find)（原作者 **Lin Zhihuang**，MIT 许可证）—— **核心代码底座**：极紧凑的 SoA 内存索引布局（~47 字节/条目）、`getattrlistbulk` 批量目录扫描、APFS 双设备与 FSEvents 实时增量同步、原生 AppKit 面板及 AI 话题基础框架。
> 2. [**joshua-wu/MacEverything**](https://github.com/joshua-wu/MacEverything) —— **功能与架构参考**：借鉴了 Everything 风格扩展过滤器（`depth:`、`len:`、`parent:`、`ww:`/`wholeword:`、`wfn:`/`wholefilename:`）、搜索框实时语法高亮与 Ghost 灰字补全、`F_NOCACHE` 索引持久化、候选循环 `__builtin_prefetch` 软件预取，以及本地 Unix Socket IPC + 内置 MCP Server 思路。

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/search-zh-dark.png">
  <img src="./assets/readme/search-zh-light.png" width="100%" alt="Oil Find Turbo v1.0.0 搜索面板：内嵌圆角搜索框与语法高亮、Turbo 蓝色竖条选中态、三段式均衡底部栏与右侧内置预览窗格">
</picture>
</p>

Oil Find Turbo 是专为 Apple Silicon（macOS 14+）打造的原生文件与本地 AI 对话搜索工具，思路类似 Windows 上的 Everything：直接在内存中维护超低占用的 SoA 文件名索引，不依赖 Spotlight。按 `⇧⌘F` 秒级唤起，输入即出结果，右侧实时预览代码/图片/PDF/AI 对话，并内置本地 MCP 服务让外部 AI Agent 直接检索你的文件与历史对话。

---

## 参考项目、核心改动与优势

### 为什么融合两个仓库，我们又做对了什么？
| 参考仓库 | 吸收与继承的部分 | Oil Find Turbo 进一步做出的超越与优势 |
| --- | --- | --- |
| [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find) | 超紧凑 SoA 内存结构（~47 B/条目）、`getattrlistbulk` 高速扫描、FSEvents 增量同步与零依赖纯系统框架 | **热查询提速 2×–14×**（64B NEON + C 层单遍融合打分 + O(N) 桶排序 + SWAR/SplitMix64 哈希）、**冷启动拼音首查提速 25×–28×**（编译期 20,992 汉字静态表）、全新 **Turbo 视觉设计**（内嵌搜索框、`TURBO` 徽标、左侧蓝色选中竖条、三段式均衡底部栏）、懒加载右侧预览窗格（`⌘P`）、Frecency 常用度置顶、`⌘T`/`⌘E`/`⌘D` 开发者动作、新增 4 个 AI 平台（Antigravity/Harness/Cursor/OpenCode）及多项真实 Bug 修复 |
| [**joshua-wu/MacEverything**](https://github.com/joshua-wu/MacEverything) | `depth:`/`len:`/`parent:`/`ww:`/`wfn:` 扩展语法、实时语法高亮与 Ghost 补全、`F_NOCACHE` 落盘、`__builtin_prefetch` 预取、本地 Unix Socket + MCP Server | **拒绝引入 GB 级内存 Trigram 倒排索引**，坚持 **~47 字节/条目**（36 万文件仅 ~17 MB 内存）；保持**单文件原子持久化**（`UUID` + `O_EXCL` + 向量化校验）而非复杂多文件 WAL；内置 `oilfind-mcp` 不仅支持文件检索，还额外提供 **AI 话题检索/阅读工具**与**设置页一键客户端配置**（自动仅显示本机已装客户端） |

### 与原版 `oil-oil/oil-find` 详细对比

| 维度 | 原版免费开源（`oil-oil/oil-find`） | **Oil Find Turbo（`v1.0.0`）** |
| --- | --- | --- |
| 核心搜索引擎 | ARM64 NEON 16B 扫描 + 分块比较排序 + FNV-1a 哈希 | **NEON 64B 展开 + 单遍融合打分 + O(N) 桶排序 + 缓冲池复用 + SWAR/SplitMix64 预取哈希 + 静态拼音表**（热查询提速 **2×–14×**，冷启动拼音首查提速 **25×–28×**，内存仍 ~47 B/条目） |
| 持久化与冷启动 | mmap 映射拷贝；PID 临时文件；运行时生成拼音表 | **直读入可变列缓冲、`F_NOCACHE` 落盘、UUID `O_EXCL` 原子替换、向量化完整性校验**，搜索路径零拼音初始化 |
| 搜索栏交互与过滤 | 纯文本输入；基础过滤器 | **实时语法高亮 + Ghost 灰字补全（`Tab` / `→`）**，新增 **`depth:`、`len:`、`parent:`、`ww:`/`wholeword:`、`wfn:`/`wholefilename:`** 与 `size:>=`/`<=` |
| 多盘归并 & 主线程合并 | Swift 堆归并；高结果集混排开销较大 | **裸指针分段归并**，修复主线程 O(N²) 与 18 万条字典分配卡顿 |
| 预览体验 | 系统 Quick Look（`空格` / `⌘Y`） | 原有 Quick Look 增强（支持多选与空框空格预览）+ **新增右侧内置混合预览窗格（`⌘P`，首次使用懒加载）**（图片/PDF/代码高亮/Markdown/配置/文件夹/压缩包/AI 对话正文） |
| 排序智能度 | 文件名匹配度 + 时间/深度固定权重 | **新增 `FrecencyStore` 常用度置顶**：按打开频率与时间衰减自动提升高频文件排位 |
| 开发者效率动作 | 打开、访达显示、拷贝、移至废纸篓 | **新增 `⌘T` 终端打开、`⌘E` 编辑器打开、`⌘D` 收藏常用查询** |
| 本地 AI 话题来源 | Claude Code、Codex、WorkBuddy | **新增 Antigravity、DeepSeek Harness、Cursor、OpenCode**；支持**按平台分组浏览**（单击/双击直达）、**未安装来源严格隐藏**、归档话题、拼音标题、`dm:` 日期过滤，并修复 Codex 删后复活与 Antigravity 子代理误导入 |
| 内置本地 MCP 服务 | 无 | **内置 `oilfind-mcp` 标准 MCP 服务**（经 `0600` 本地 Unix Socket 暴露 5 个文件与 AI 话题工具）+ 设置页一键配置（自动仅显示本机已装客户端） |
| 索引覆盖范围 | 4 个常规范围开关 | **新增「Everything 全盘模式」一键开关**，及 `CoreServices/Applications`、废纸篓/缓存、挂载 `.dmg` 镜像开关；完善 Unicode 折叠与符号链接 `.app` 识别 |
| 界面视觉与布局 | 极简白板样式；底部快捷键全部挤在右侧 | **全新 Turbo 视觉语言**：顶部强调边线、内嵌圆角搜索框与 `TURBO` 徽标、胶囊式筛选/排序按钮、结果行 3pt 左侧蓝色强调竖条，以及**三段式均衡底部栏**（左侧状态指示点、中间居中键帽、右侧分隔工具区） |
| 更新与本地构建 | 每日自动检查官方更新 | **禁用官方自动更新**避免覆盖本地版本；`scripts/install.sh` 覆盖安装前**先清理旧包确保严格代码签名通过**，并自动清理 `build/` 与 LaunchServices 残留 |

---

## 本 Fork 核心优化详解

### 1. 搜索引擎与哈希表底层重构
- **ARM64 NEON 64B 展开与无分支折叠**（`Sources/COilFind/coilfind.c`）：`sift_find` 展开至 64 字节/轮；大小写无关匹配利用 `vorrq_u8(v, 0x20)` 替代多指令折叠，非字母字节零折叠开销。
- **指数跳跃 + 二分定位偏移表**：`sift_scan_entries` 消除稀疏命中对 `nameOff[]` 的线性空扫。
- **C 层单遍融合扫描与打分**：新增 `sift_scan_score_name`、`sift_filter_score_entries`、`sift_mark_descendant_dirs`、`sift_recent_chunk`，直接复用命中偏移判定匹配质量并同步输出分数直方图，短尾/单字符质量检查走内联标量避免反复启动 NEON。
- **O(N) 桶排序与直方图 Top-5000**：相关度排序用 4096 桶计数排序与并行散射替代分块 `Array.sort` + 单线程堆归并；大结果集直接由直方图确定 Top-5000 阈值，不再维护每块堆和全量掩码。
- **零分配缓冲池与多核扩展**：引入 `ScratchPool` 复用 worker 临时缓冲；空查询 `recent()` 改多核分块并行；锚定前缀正则（如 `^IMG_\d+`）接入 SIMD 驱动；`MultiSearcher` 使用裸指针连续分段拷贝合并。
- **SWAR + SplitMix64 预取哈希与候选循环预取**：替换原 FNV-1a 解决高位冲突导致的线性探测长链，加入 16 槽位预取，并在 `sift_scan_candidates` / `sift_score_name_batch` 加入软件预取（`__builtin_prefetch`）。
- **冷启动拼音首查提速 25×–28× 与直读持久化**（`Sources/OilFindCore/PinyinTable.swift`、`IndexStore+Persistence.swift`）：搜索直接复用索引内已存拼音键，构建与 AI 话题匹配使用编译期静态拼音表（20,992 汉字逐字对齐系统读音），彻底消除首次拼音搜索 ~225 ms 卡顿；保存使用 `F_NOCACHE` + `UUID`/`O_EXCL` 独立临时文件原子替换，加载直接读入可变列并做向量化完整性校验（详见 [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md)）。

### 2. 新增实用功能
- **搜索栏实时语法高亮与 Ghost 灰字补全**（`Sources/OilFindApp/SearchField.swift`）：无污染 Undo 栈的实时语法着色（紫色过滤器、蓝色参数、橙色引号、红色逻辑符），并结合收藏查询、历史记录与过滤关键字提供行内灰字补全（`Tab` 或行尾 `→` 一键采纳）。
- **Everything 风格扩展过滤器**（`Sources/OilFindCore/Query.swift`、`Searcher.swift`）：新增 `depth:`（目录深度）、`len:`（文件名长度）、`parent:`（直接父目录）、`ww:` / `wholeword:`（整词边界匹配）、`wfn:` / `wholefilename:`（完整文件名精确匹配）及 `size:>=` / `size:<=`。
- **内置右侧混合预览窗格（`⌘P`）**（`Sources/OilFindApp/PreviewPane.swift`）：首次打开时按需懒创建；实时预览图片（含尺寸）、PDF（首页与页数）、代码/Markdown/配置语法高亮、文件夹子项列表、ZIP/TAR 压缩包条目、Quick Look 缩略图及 AI 对话正文。
- **Frecency 常用度加权**（`Sources/OilFindCore/FrecencyStore.swift`、`SearchPresentation.swift`）：记录打开频次与最近打开时间，按半衰期平滑衰减置顶高频目标，且仅重排前 300 项前缀，不复制海量尾部结果。
- **开发者快捷动作**（`Sources/OilFindApp/DeveloperActions.swift`）：
  - `⌘T`：在终端打开选中目录或文件所在目录（自动识别 Ghostty / Warp / iTerm2 / Terminal，可在设置指定）。
  - `⌘E`：用代码编辑器打开选中项（自动识别 Antigravity / Cursor / VS Code / Zed / Windsurf / Xcode）。
- **收藏查询（`⌘D`）**（`Sources/OilFindApp/SavedSearches.swift`）：一键固定常用搜索条件，搜索框历史菜单直接复用。
- **本地 AI 话题扩展与平台分组视图**（`Sources/OilFindApp/AITopics/`）：支持 **Claude Code、Codex、WorkBuddy、Antigravity、DeepSeek Harness、Cursor、OpenCode**；在「AI 话题」标签空查询时按已安装平台分组展示（单击/双击/`↵`/`→` 进入，`←`/`Esc` 返回）；严格遵守**本机未安装则不显示**原则；修复 Codex 已删除会话被残留日志复活、Antigravity 子代理误导入为未命名话题等问题。
- **内置本地 MCP Server（`oilfind-mcp`）**（`Sources/OilFindApp/LocalIPCServer.swift`、`MCPConfigManager.swift`、`Sources/oilfind-mcp/`）：通过仅当前用户可读写的 Unix Socket（`0600`，`~/Library/Application Support/Oil Find/ipc.sock`）向外部 AI Agent 暴露 `search_files`、`recent_files`、`index_status`、`search_ai_topics`、`read_ai_topic` 五个工具，并在设置页提供一键配置（Claude Code、Claude Desktop、Codex、Antigravity、Cursor、OpenCode，仅显示本机已安装客户端）。
- **全盘模式与权限体验**：设置页新增一键「Everything 全盘模式」及 `CoreServices/Applications`、废纸篓/缓存、挂载 `.dmg` 镜像选项；唤起面板时自动同步检测完全磁盘访问权限状态。

---

## 实测性能对比

以下在同一台 **Apple M4（10 核）** 上用本仓库 `oilfind-cli` Release 构建对比原版基线与本 Fork（单盘为本机真实 34.4 万条索引，多盘为本机 34.4 万 + 两块各 100 万条目共 234 万条目，每条查询 20 次取中位数，常驻内存保持 **~47 字节/条目** 不变）：

### 单盘（~344K 真实条目）
| 测试项 | 原版中位数 / p95 | 本 Fork 中位数 / p95 | 提速 |
| --- | ---: | ---: | ---: |
| `buildHash`（哈希表构建） | 53.59 ms | **7.45 ms** | **7.2×** |
| `a`（18 万命中） | 13.43 / 19.99 ms | **1.32 / 1.59 ms** | **10.2×** |
| `e`（6.4 万命中） | 5.19 / 6.45 ms | **1.32 / 1.51 ms** | **3.9×** |
| `re`（1.2 万命中） | 0.98 / 1.11 ms | **0.28 / 0.37 ms** | **3.5×** |
| `kind:image`（8 千命中） | 0.28 / 0.28 ms | **0.11 / 0.12 ms** | **2.7×** |
| `regex:^IMG_\d+` | 1.32 / 1.34 ms | **0.09 / 0.11 ms** | **14.2×** |
| `(empty)` 最近文件 | 0.53 / 0.59 ms | **0.24 / 0.27 ms** | **2.2×** |
| `typing readme`（逐字输入+退格） | 3.61 / 3.72 ms | **1.58 / 2.38 ms** | **2.3×** |

### 多盘（234 万条目）
| 测试项 | 原版中位数 / p95 | 本 Fork 中位数 / p95 | 提速 |
| --- | ---: | ---: | ---: |
| `a`（18.4 万命中） | 18.66 / 19.52 ms | **1.74 / 2.01 ms** | **10.7×** |
| `kind:image`（10.8 万命中） | 6.76 / 6.94 ms | **0.77 / 0.87 ms** | **8.8×** |
| `item`（200 万命中） | 24.10 / 24.69 ms | **7.34 / 7.56 ms** | **3.3×** |
| `readme`（2.4 千命中） | 0.90 / 1.03 ms | **0.48 / 0.65 ms** | **1.9×** |

### 冷启动首次搜索（~359K 真实条目，每次独立新进程）
| 测试项 | 优化前 P50 | 优化后 P50 | 提速 |
| --- | ---: | ---: | ---: |
| 首次搜索 `wd` | 232.54 ms | **8.22 ms** | **28.3×** |
| 首次搜索 `file:wd` | 232.97 ms | **8.69 ms** | **26.8×** |
| 首次搜索 `wd ext:md` | 233.77 ms | **8.43 ms** | **27.7×** |
| 单独加载 `IndexStore.load`（31 组） | 2.10 ms | **1.89 ms** | **1.11×** |
| 调试面板快照 `wd`（含 AppKit 布局与 PNG） | 558.89 ms | **298.53 ms** | **1.87×** |

完整测试报告与可复现脚本见 [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) 与 [`Tests/Scripts/benchmark_cold_load.py`](./Tests/Scripts/benchmark_cold_load.py)。

---

## 搜索语法与快捷键

### 常用搜索语法
| 输入 | 作用 |
| --- | --- |
| `wd`、`wendang` | 拼音首字母或全拼（支持中文文件名与 AI 话题标题） |
| `foo bar` / `foo \| bar` | 同时包含（AND） / 包含其一（OR） |
| `readme !node_modules` | 排除名称或上级目录匹配项 |
| `*.png` / `~/Desktop/ png` | 通配符 / 限定目录子树 |
| `ext:pdf,docx` / `noext:` | 按扩展名 / 无扩展名文件 |
| `kind:image` / `file:` / `folder:` | 按类型筛选（folder、app、doc、image、video、audio、code、archive） |
| `size:>=10mb` / `dm:today` | 按大小（`>`、`>=`、`<`、`<=`、`..`） / 按修改时间（`dm:7d`、`dm:week`、`dm:2026-10-01` 等） |
| `depth:<=3` / `len:>20` | **按目录深度 / 文件名字节长度筛选**（本 Fork 新增） |
| `parent:Sources` | **按直接父目录名称筛选**（本 Fork 新增） |
| `ww:test` / `wfn:Package.swift` | **整词匹配（`wholeword:`） / 完整文件名精确匹配（`wholefilename:`）**（本 Fork 新增） |
| `regex:^IMG_\d+` / `case:README` | 正则表达式 / 区分大小写 |

### 快捷键（含本 Fork 新增项）
| 按键 | 作用 |
| --- | --- |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>F</kbd> | 唤起 / 隐藏搜索面板（可在设置中修改） |
| <kbd>Return</kbd> / <kbd>⌘</kbd><kbd>Return</kbd> | 打开 / 在访达中显示 |
| <kbd>⌘</kbd><kbd>P</kbd> | **切换右侧内置预览窗格**（本 Fork 新增） |
| <kbd>⌘</kbd><kbd>T</kbd> / <kbd>⌘</kbd><kbd>E</kbd> | **在终端打开所在目录 / 在代码编辑器中打开**（本 Fork 新增） |
| <kbd>⌘</kbd><kbd>D</kbd> | **收藏 / 取消收藏当前查询**（本 Fork 新增） |
| <kbd>空格</kbd> / <kbd>⌘</kbd><kbd>Y</kbd> | Quick Look 预览（支持多选预览与空框预览） |
| <kbd>⌘</kbd><kbd>C</kbd> / <kbd>⌥</kbd><kbd>⌘</kbd><kbd>C</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>C</kbd> | 拷贝文件 / 拷贝路径 / 拷贝名称 |
| <kbd>⌘</kbd><kbd>⌫</kbd> | 移到废纸篓（支持 `Shift` 多选批量删除） |
| <kbd>Tab</kbd> / 行尾 <kbd>→</kbd> | **采纳 Ghost 灰字补全**；无补全时 `Tab` 切换分类 |
| <kbd>单击</kbd> / <kbd>↵</kbd> / <kbd>→</kbd> / <kbd>←</kbd> | **AI 话题按平台分组浏览**（进入 / 返回） |
| <kbd>⌘</kbd><kbd>1</kbd>…<kbd>9</kbd> | 切换文件类型或 AI 话题分类 |
| <kbd>⌘</kbd><kbd>K</kbd> / <kbd>⌘</kbd><kbd>/</kbd> | 清空搜索 / 打开语法速查 |

---

## 下载安装与从源码构建

### 方式一：直接下载 Release（推荐）
1. 前往 [**Releases**](https://github.com/mali20040111/oil-find-turbo/releases/latest) 下载最新 `Oil-Find-*-arm64.dmg`（打开后将 `Oil Find.app` 拖入 `Applications`），或下载 `.zip` 解压后拖入「应用程序」。
2. 由于本 Fork 为个人免费自编译（ad-hoc 签名，未经过 Apple 商业公证），首次打开如果系统提示无法验证开发者，在终端执行一次：
   ```sh
   xattr -cr "/Applications/Oil Find.app"
   ```
   然后即可正常打开使用（按 `⇧⌘F` 唤起搜索面板）。

### 方式二：从源码构建
需要 **macOS 14+**、**Apple Silicon（M 系列芯片）** 以及 **Xcode Command Line Tools**（无需安装完整 Xcode 即可编译与打包）：

```sh
git clone https://github.com/mali20040111/oil-find-turbo.git
cd oil-find-turbo
scripts/install.sh     # 编译 Release、覆盖安装到 /Applications/Oil Find.app 并自动清理 build/
```

- **保留完全磁盘访问权限小技巧**：默认自编译使用临时（ad-hoc）签名，每次重编后 macOS 可能会要求重新勾选「完全磁盘访问权限」。运行一次 `scripts/create-signing-cert.sh` 创建本地自签名证书后，后续用 `scripts/install.sh` 覆盖安装即可自动保留权限。
- **跑性能基准**：
  ```sh
  .build/release/oilfind-cli bench --db "$HOME/Library/Application Support/Oil Find/index.oilfind"
  .build/release/oilfind-cli multi-bench --db "$HOME/Library/Application Support/Oil Find/index.oilfind"
  ```
- **卸载**：退出 Oil Find，删除 `/Applications/Oil Find.app` 和 `~/Library/Application Support/Oil Find` 即可。

---

## 隐私与限制

- **纯本地运行、零上传**：文件索引、Frecency 记录、本地 AI 话题索引（Claude Code、Codex、WorkBuddy、Antigravity、DeepSeek Harness、Cursor、OpenCode）以及仅限本机当前用户（`0600`）访问的 MCP Unix Socket 全部只保存在 `~/Library/Application Support/Oil Find/`。本 Fork 已禁用自动更新联网检查。
- **系统限制**：仅支持 Apple Silicon 与 macOS 14+；不支持网络卷；仅索引已连接的外置磁盘（拔出后不支持离线搜索）。

## 项目结构

| 目录 | 说明 |
| --- | --- |
| `Sources/COilFind` | C 层：NEON 64B 搜索、融合打分、`getattrlistbulk` 目录读取、SWAR 哈希与 Bloom 过滤 |
| `Sources/OilFindCore` | 扫描、SoA 索引、查询解析、O(N) 桶排序搜索、FSEvents 增量更新、持久化与 `FrecencyStore` |
| `Sources/OilFindApp` | AppKit 面板、右侧 `PreviewPane`、`SearchField` 语法高亮与补全、`LocalIPCServer`、`MCPConfigManager`、`DeveloperActions`、`SavedSearches`、设置与 `AITopics/` |
| `Sources/OilFind` | 应用组装入口 |
| `Sources/oilfind-mcp` | 零依赖独立 MCP stdio 服务（随 `Oil Find.app` 一同打包签名） |
| `Sources/oilfind-cli` | 命令行扫描、查询校验与单盘/多盘性能基准工具 |

更多架构与实测细节见 [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md)、[docs/AI_TOPICS.md](./docs/AI_TOPICS.md)、[docs/LOAD_PERFORMANCE.md](./docs/LOAD_PERFORMANCE.md) 与 [AGENTS.md](./AGENTS.md)。

## 许可证与致谢

- 本仓库沿用 [**MIT License**](./LICENSE)（`Copyright (c) 2026 Lin Zhihuang`）。
- **核心代码底座**：感谢 **Lin Zhihuang（[@oil-oil](https://github.com/oil-oil)）** 开源了架构极度克制、设计出色的 [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find)。
- **功能与架构参考**：感谢 **[@joshua-wu](https://github.com/joshua-wu)** 开源的 [**MacEverything**](https://github.com/joshua-wu/MacEverything)，为本项目的 Everything 扩展过滤语法、搜索框语法高亮/Ghost 补全、`F_NOCACHE`/预取调优以及内置本地 MCP Server 提供了关键灵感。
- **项目维护与协作者**：由 **Betsy（[@mali20040111](https://github.com/mali20040111)）** 与 **Antigravity** 共同完成重构、性能优化、视觉升级与维护。

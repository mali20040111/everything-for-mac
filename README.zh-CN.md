<div align="center">

# Everything

**面向 Apple Silicon 的亚毫秒级 macOS 原生文件、语义应用与本地 AI 对话搜索工具。**  
*不依赖 Spotlight · 仅 ~46 字节/条目内存 · 空闲 0.0% CPU · 三层应用语义搜索 · 内置混合预览窗格 · 7 大 AI 平台 · 本地 MCP Server。*

<p>
  <a href="https://github.com/mali20040111/everything-for-mac/releases/latest"><img src="https://img.shields.io/badge/release-v1.0.7-2563eb?style=flat-square" alt="Release v1.0.7"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-111827?style=flat-square" alt="macOS 14+ Apple Silicon">
  <img src="https://img.shields.io/badge/内存占用-~46%20B%2F条目-059669?style=flat-square" alt="~46 字节/条目内存">
  <img src="https://img.shields.io/badge/空闲%20CPU-0.0%25-0d9488?style=flat-square" alt="空闲 0.0% CPU">
  <img src="https://img.shields.io/badge/MCP-内置本地服务-7c3aed?style=flat-square" alt="内置本地 MCP Server">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-4b5563?style=flat-square" alt="MIT License"></a>
</p>

<p>
  <a href="https://github.com/mali20040111/everything-for-mac/releases/latest"><b>下载 v1.0.7</b></a>
  &nbsp;·&nbsp;
  <a href="./README.md">English</a>
  &nbsp;·&nbsp;
  <a href="#为什么选择-everything">对比优势</a>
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
  <img src="./assets/readme/search-zh-light.png" width="100%" alt="Everything 搜索面板：实时语法高亮、极速结果列表、右侧内置混合预览窗格与底部一键拷贝路径">
</picture>

</div>

---

## 项目简介

**Everything** 为 Apple 芯片 Mac 带来媲美 Windows Everything 的击键即现全盘检索体验，并进一步融合了**应用语义启动、原生混合预览与本地 AI Agent 工作流**。

无需 Spotlight（`mds`）索引——它通过 `getattrlistbulk` 直接扫描磁盘，将海量文件名压入极致紧凑的 **SoA（Structure-of-Arrays）** 内存结构（**~46 字节/条目**，35 万文件数组仅占 ~16 MB），依托合并后的 **FSEvents** 低功耗同步磁盘变动，支持按中文/分类/自定义别名秒开应用、右侧实时预览代码/图片/PDF/AI 对话，并内置零依赖 **本地 MCP Server** 让外部 AI 编程助手亚毫秒级检索你的文件与历史对话。

---

## 为什么选择 Everything？

与常见 macOS 搜索与启动工具的核心维度对比：

| 对比维度 | macOS Spotlight | Raycast / Alfred | 重内存 Trigram 方案（`MacEverything`） | **Everything（本项目）** |
| --- | --- | --- | --- | --- |
| **全盘文件检索速度（35 万+ 条目）** | `mds` 重建时易卡顿或漏搜 | 文件搜索仍依赖 Spotlight | 亚毫秒，但索引内存大 | **中位数 0.09–0.26 ms**（64B ARM64 NEON + O(N) 桶排序） |
| **内存占用** | `mds_stores` 易周期性飙升 | 依赖 Spotlight + 扩展开销 | GB 级 Trigram 倒排索引 | **~46 字节/条目**（数组 ~16 MB / 整应用常驻 ~83 MB） |
| **空闲 CPU / GPU / 能耗** | 后台 `mds` 周期高占用 | 扩展常驻唤醒 | 多文件 WAL 与高频刷新 | **空闲 0.0% CPU**（O(1) `appVersion`、合并 FSEvents、隐藏释放 GPU 模糊） |
| **高阶文件搜索语法** | 较弱（基础 `kind:`/`date:`） | 简单过滤 | 支持 Everything 语法 | **完整 Everything 扩展语法** + 无损 Undo 实时着色 + Ghost 灰字补全 |
| **应用语义搜索与启动** | 本地化名 + `MDItemKeywords` | 内置 + 手动别名 | 仅按文件名 | **三层应用语义搜索**（本地化名 + `Info.plist`/分类 + 生态兜底 + 自定义别名 + 拼音 + Frecency） |
| **中文拼音搜索** | 较弱 / 冷启动慢 | 需插件，支持有限 | 基础支持 | **冷启动拼音首查提速 28×**（编译期 20,992 汉字静态表，冷查 8.2 ms） |
| **内置文件预览** | 仅 Quick Look 弹窗 | Quick Look / 基础预览 | 较基础 | **内置混合预览窗格（`⌘P`）**（1px 可拖拽分割线、代码高亮、图片缓存、一键**拷贝路径** + Quick Look `Esc` 稳定返回） |
| **本地 AI 对话检索** | 不支持 | 不支持 | 不支持 | **原生覆盖 7 大 AI 平台**（Claude Code、Codex、Antigravity、Cursor、DeepSeek Harness、OpenCode、WorkBuddy） |
| **本地 MCP Server** | 不支持 | 不支持 | 仅文件搜索 | **内置 `everything-mcp`**（`0600` Unix Socket、文件+AI 对话工具、设置页一键配置） |
| **依赖与开源协议** | 闭源系统组件 | 闭源 / Pro 付费 | 开源 | **零第三方依赖 · 纯 Swift + C · MIT 开源免费** |

---

## 核心亮点

### 1. 亚毫秒级 ARM64 NEON 引擎 & 冷启动拼音首查 28× 提速
- **ARM64 NEON 64B 展开引擎**（`Sources/CMacEverything/cmaceverything.c`）：单指令 ASCII 大小写折叠（`vorrq_u8(v, 0x20)`）、`nameOff[]` 指数跳跃+二分定位、候选循环 `__builtin_prefetch` 软件预取，以及覆盖 `ext:`/`noext:`/`size:`/`dm:`/`depth:`/`len:`/`kind:` 的 C 层单遍融合过滤打分。
- **O(N) 桶排序与零分配缓冲池**：4096 桶计数排序 + 紧凑直方图拷贝与大结果集并行归并、`ScratchPool` 跨查询复用、锚定前缀正则（`^IMG_\d+`）走 SIMD 驱动，以及 SWAR + SplitMix64 16 槽预取哈希（哈希表构建提速 9.2×）。
- **冷启动拼音首查提速 25×–28×**：将 20,992 个汉字读音编译为静态表（`PinyinTable.swift`），搜索热路径直接复用索引内已存拼音键，冷启动首次拼音查询 `wd` 从 **232.54 ms 降至 8.22 ms**（详测见 [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md)）。
- **单文件原子持久化**：索引直读入可变 SoA 缓冲（冷加载 ~2.5 ms）、落盘启用 `F_NOCACHE` 避免污染系统页缓存、并发保存采用 `UUID` + `O_EXCL` 原子替换并做向量化完整性校验（`sift_validate_index`）。

### 2. 三层应用语义搜索与自定义别名 *（v1.0.6 新增）*
纯文件名搜索经常搜不到“磁盘名是英文、习惯叫中文或功能词”的软件（比如搜「终端」想同时弹出 `Terminal` 和 `Ghostty`，搜「音乐」弹出苹果音乐和网易云）。Everything 在不增加底层文件索引内存的前提下，新增三层融合方案：
- **第 1 层（全自动提取）**：后台增量读取顶层 `.app` 的系统本地化显示名、`Info.plist` / `InfoPlist.strings` 中的 `MDItemKeywords`、高区分度 `LSApplicationCategoryType` 以及严格限定的文档类型 / URL Schemes（自动识别终端、浏览器、邮件、解压、音视频、PDF、Markdown 等，同时严格排除 VS Code、Xcode、Shadowrocket 等非终端软件的误判），自动进行中英概念展开并生成全拼/首字母。
- **第 2 层（常见“哑巴 App”兜底表）**：补齐未声明关键词的高频生态软件（如 `Maccy`→剪贴板、`PixPin`→截图、`Clash Verge`/`v2rayN`→代理、`网易云`/`QQ音乐`/`Spotify`→音乐、`WeChat`/`Telegram`→聊天等）。
- **第 3 层（用户自定义别名，右键 + 设置双向同步）**：在结果列表右键任意 `.app` 点击「设置搜索别名…」，或在 **设置 → 应用搜索别名** 中统一添加、编辑和移除，支持逗号/空格/引号短语并自动支持拼音，即时生效。
- **相关度融合排序 + Frecency 常用度联动**：按与 C 引擎同量纲分值排入前列（本地化精确名 > 自定义别名 > 分类/关键词 > 普通文件子串），并叠加 `FrecencyStore` 加权——平时常开 `Ghostty` 用两次就会自然顶到 `Terminal` 前面，并在副标题轻提示高亮匹配词。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/app-semantic-zh-dark.png">
    <img src="./assets/readme/app-semantic-zh-light.png" width="100%" alt="Everything 三层应用语义搜索：搜终端同时弹出 Ghostty 与 Terminal 并高亮匹配标签">
  </picture>
</p>

### 3. 搜索栏实时语法高亮、Ghost 补全与扩展过滤
- **“文件”标签（v1.0.7 新增）** 排除文件夹和应用。MCP 的 `search_files` 和 `recent_files` 也支持传入 `"kind": "file"`。
- **无损 Undo 栈的实时语法高亮**（`Sources/MacEverythingApp/SearchField.swift`）：实时区分着色过滤器（紫）、参数（蓝）、引号短语（橙）与逻辑符（红），不影响 `⌘Z` 撤销。
- **行内 Ghost 灰字补全**：综合收藏查询、历史记录与语法关键字给出行内预测，按 `Tab` 或行尾 `→` 一键采纳。
- **Everything 风格扩展语法**：支持全套分类快捷前缀（`music:`、`audio:`、`video:`、`movie:`、`image:`、`pic:`、`photo:`、`doc:`、`document:`、`app:`、`application:`、`exe:`、`code:`、`archive:`、`zip:`、`dir:`，支持单独筛选或接关键词如 `music:bach`），以及 `file:`、`folder:`、`ext:`、`noext:`、`kind:`、`depth:`、`len:`、`parent:`、`ww:`/`wholeword:`、`wfn:`/`wholefilename:`、`size:>=`/`<=`、`dm:`、`regex:`、`case:`、通配符与路径子树。
- **显式正序 / 倒序排序**：清晰列出 `名称（A→Z / Z→A）`、`修改时间（从新到旧 / 从旧到新）`、`大小（从大到小 / 从小到大）`，实时显示方向箭头，空搜索框与过滤查询下均即时生效。

### 4. 内置混合预览窗格、可点击快捷栏与极致低能耗常驻
- **按需懒加载混合预览窗格（`⌘P`）**：极简 **1px 可拖拽分割线**（双击还原、记忆宽度）与原生悬浮滚动条；重构后的 94pt 底部信息区留白舒适、文件名/路径支持悬停完整提示并在路径旁内置 **「拷贝路径」按钮**；支持图片（尺寸 + 离屏解码 + 24 项会话级缓存，关闭面板自动释放内存）、PDF、代码/Markdown/JSON/YAML 语法高亮、文件夹、ZIP/TAR 压缩包与 AI 对话正文预览。
- **底部快捷栏露出 `⌥⌘C 拷贝路径` + Quick Look `Esc` 稳定返回**：底部快捷提示全部支持悬停微亮与鼠标直接点击，按面板宽度自适应排布不截断；空格 / `⌘Y` 打开 Quick Look 预览时自动激活并挂载本地按键监听，按 `Esc` / `空格` 100% 稳定返回搜索面板。
- **专为常驻打造的低 CPU / GPU / 低能耗设计**：
  - **`IndexStore.appVersion` O(1) 变更追踪**：后台无关文件变动不触发任何全盘扫描（空闲扫描次数为 0）。
  - **FSEvents 突发合并与全量定时器节电合并**：移除 `kFSEventStreamCreateFlagNoDefer`（`0.35s` 合并窗口），所有定时器均配置 `tolerance` / `leeway`。
  - **隐藏面板自动停用 GPU 背景模糊**：收起窗口即切换 `NSVisualEffectView` 为 `.inactive` 并释放预览位图缓存，实测常驻空闲 **0.0% CPU**、约 **83 MB 内存**。
- **开发者快捷键**：`⌘T` 在终端打开目录（Ghostty / Warp / iTerm2 / Terminal）；`⌘E` 在编辑器打开（Antigravity / Cursor / VS Code / Zed / Windsurf / Xcode）；`⌘D` 收藏常用查询。

### 5. 7 大本地 AI 平台对话检索
- **完整支持**：**Claude Code**（CLI 与桌面端）、**Codex**、**WorkBuddy**、**Antigravity**、**DeepSeek Harness**、**Cursor**、**OpenCode**。
- **平台 → 项目两级目录浏览**：在「AI 对话」标签空查询时按已安装平台分组，进入平台后通过 SQL `GROUP BY` 按**项目文件夹**（及「其他对话」）整齐归类——单击、双击、`↵` 或 `→` 逐级进入（`←` / `Esc` 逐级返回）；任意层级输入关键字即可即时全文检索。
- **严格存在性隐藏与零功耗控制**：未安装且无缓存对话的 AI 工具绝不显示；WAL 安全只读同步（排除 `-shm` 自触发循环），提供**实时后台监听**独立开关与**立即同步**按钮、拼音标题检索、`dm:` 日期过滤与归档对话开关。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/readme/ai-topics-zh-dark.png">
    <img src="./assets/readme/ai-topics-zh-light.png" width="100%" alt="Everything 本地 AI 对话视图：跨 7 大平台全文检索历史对话并实时预览">
  </picture>
</p>

### 6. 内置本地 MCP Server（`everything-mcp`）
- 随应用打包的零依赖标准 MCP stdio 服务（`Everything.app/Contents/MacOS/everything-mcp`），通过仅当前用户可读写的 Unix Socket（`0600`，`~/Library/Application Support/Everything/ipc.sock`）通信。
- 设置页提供 **一键客户端配置**（支持 **Claude Code、Claude Desktop、Codex、Antigravity、Cursor、OpenCode**，自动只显示本机已安装客户端）。

---

## 实测性能数据

测试平台：**Apple M4（10 核）**，`maceverything-cli` Release 构建，基于本机真实索引（**351K–361K 条目**，数组内存仅 **46.4 字节/条目**，约 16.3 MB；应用常驻空闲 **0.0% CPU**，整进程约 **83 MB RSS**）：

### 热查询性能 — 单盘（~351K 条目）与多盘（234 万条目）
| 测试项 | 优化前基线（中位数 / p95） | **Everything**（中位数 / p95） | 提速 |
| --- | ---: | ---: | ---: |
| `buildHash`（哈希表构建） | 53.59 ms | **5.81 ms** | **9.2×** |
| `a`（17.8 万命中） | 13.43 / 19.99 ms | **1.34 / 1.59 ms** | **10.0×** |
| `e`（6.4 万命中） | 5.19 / 6.45 ms | **1.40 / 1.67 ms** | **3.7×** |
| `re`（1.15 万命中） | 0.98 / 1.11 ms | **0.26 / 0.44 ms** | **3.8×** |
| `kind:image`（8.8 千命中） | 0.28 / 0.28 ms | **0.11 / 0.12 ms** | **2.5×** |
| `dm:7d ext:md`（C 层融合过滤） | 0.41 ms | **0.14 / 0.18 ms** | **3.0×** |
| `regex:^IMG_\d+` | 1.32 / 1.34 ms | **0.09 / 0.14 ms** | **15.3×** |
| 多盘 `a`（234 万条目） | 18.66 / 19.52 ms | **1.74 / 2.01 ms** | **10.7×** |
| 多盘 `kind:image`（234 万条目） | 6.76 / 6.94 ms | **0.70 / 0.72 ms** | **9.7×** |

### 冷启动首次搜索（~359K 真实条目，每次独立新进程）
| 测试项 | 优化前 P50 | **Everything** P50 | 提速 |
| --- | ---: | ---: | ---: |
| 首次搜索 `wd` | 232.54 ms | **8.22 ms** | **28.3×** |
| 首次搜索 `file:wd` | 232.97 ms | **8.69 ms** | **26.8×** |
| 首次搜索 `wd ext:md` | 233.77 ms | **8.43 ms** | **27.7×** |
| 单独加载 `IndexStore.load` | 2.10 ms | **1.89–2.51 ms** | **~1.1×** |

完整测试方法与复现脚本见 [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) · [`Tests/Scripts/benchmark_cold_load.py`](./Tests/Scripts/benchmark_cold_load.py)。

---

## 内置本地 MCP Server

让任何本地 AI 编程助手以亚毫秒级速度直接查询你的文件与 AI 历史对话，无需缓慢地反复调用 `find` / `mdfind`：

| MCP 工具 | 能力说明 |
| --- | --- |
| `search_files` | 支持完整 Everything 语法检索本地文件（`ext:`、`depth:`、`parent:`、`ww:`、`wfn:`、`size:`、`dm:`、`regex:`、拼音） |
| `recent_files` | 获取最近修改的文件列表（支持按文件类型过滤） |
| `index_status` | 查看索引条目数、已挂载磁盘源及本机已安装 AI 平台统计 |
| `search_ai_topics` | 全文检索本地 AI 历史对话（支持按平台筛选） |
| `read_ai_topic` | 读取命中 AI 对话的最新消息内容 |

在应用 **设置 → AI 工具集成 (MCP)** 中即可一键为本机已安装的 AI 客户端写入配置，也可手动将命令指向 `/Applications/Everything.app/Contents/MacOS/everything-mcp`。

---

## 搜索语法与快捷键

点选 **文件** 可跨格式搜索，包括无扩展名和未知格式的文件，排除文件夹、应用和 AI 对话。也可从 **全部** 按一次 Tab 切换（有灰字补全时优先采纳补全）。原有的 `file:` 语法仍会匹配应用。

### 常用搜索语法
| 输入 | 作用 |
| --- | --- |
| `终端`、`zd`、`音乐`、`截图` | 三层应用语义搜索（本地化名、`MDItemKeywords`、分类、内置与自定义别名）+ 拼音 |
| `wd`、`wendang` | 拼音首字母或全拼（同时支持文件名、应用别名与 AI 对话标题） |
| `foo bar` / `foo \| bar` / `!node_modules` | 同时包含（AND） / 包含其一（OR） / 排除名称或上级目录 |
| `*.png` / `~/Desktop/ png` | 通配符 / 限定目录子树 |
| `ext:pdf,docx` / `noext:` | 按扩展名 / 无扩展名文件 |
| `file:` / `folder:` / `dir:` | 仅文件（`file:report`） / 仅文件夹（`folder:src`、`dir:`） |
| `music:` / `video:` / `app:` | 分类快捷前缀（`audio:`、`music:`、`video:`、`movie:`、`image:`、`pic:`、`photo:`、`doc:`、`document:`、`app:`、`application:`、`exe:`、`code:`、`archive:`、`zip:`） |
| `kind:code` | 按类型筛选（`folder`、`app`、`doc`、`image`、`video`、`audio`、`code`、`archive`） |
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
| <kbd>单击</kbd> / <kbd>↵</kbd> / <kbd>→</kbd> / <kbd>←</kbd> | 按平台与项目浏览 AI 对话（进入 / 返回） |
| <kbd>空格</kbd> / <kbd>⌘</kbd><kbd>Y</kbd> | Quick Look 预览（按 `Esc` / `空格` 稳定返回 Everything 面板） |
| <kbd>⌘</kbd><kbd>C</kbd> / <kbd>⌥</kbd><kbd>⌘</kbd><kbd>C</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>C</kbd> | 拷贝文件 / 拷贝路径（右侧预览栏与底部栏均可直接点击） / 拷贝名称 |
| <kbd>⌘</kbd><kbd>⌫</kbd> | 移到废纸篓（支持 `Shift` 多选批量删除） |
| <kbd>⌘</kbd><kbd>1</kbd>…<kbd>9</kbd> / <kbd>⌘</kbd><kbd>K</kbd> / <kbd>⌘</kbd><kbd>/</kbd> / <kbd>⌘</kbd><kbd>Q</kbd> | 切换分类 / 清空搜索 / 打开语法速查 / 退出 Everything |

---

## 安装与源码构建

### 方式一：直接下载预编译 Release（推荐）
1. 前往 [**GitHub Releases**](https://github.com/mali20040111/everything-for-mac/releases/latest) 下载 **`Everything-v1.0.7-arm64.dmg`**（将 `Everything.app` 拖入 `Applications`）或 `.zip`。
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

- **纯本地运行、零上传**：文件索引、自定义应用别名、Frecency 记录、本地 AI 对话索引与 `0600` 本地 MCP Socket 全部只保存在 `~/Library/Application Support/Everything/`；手动「检查更新…」仅读取本仓库的 GitHub Releases API。
- **零第三方依赖**：纯 Swift 5 + 单个 C 目标（`CMacEverything`），只使用 Apple 系统框架。
- **代码目录**：
  - `Sources/CMacEverything` — 64B NEON 搜索、融合打分、整词匹配、预取、`getattrlistbulk`、SWAR/SplitMix64 哈希与向量化校验
  - `Sources/MacEverythingCore` — 扫描、SoA 索引（含 O(1) `appVersion`）、编译期静态 `PinyinTable`、查询解析、O(N) 桶排序搜索、合并式 FSEvents 同步、`F_NOCACHE` 持久化、`FrecencyStore`
  - `Sources/MacEverythingApp` — AppKit 面板、`SearchField` 语法高亮与 Ghost 补全、`AppSemanticIndex` 与 `AppAliasStore`、`PreviewPane`（离屏缓存解码 + 一键拷贝路径）、可点击 `FooterBar`、`LocalIPCServer`、`MCPConfigManager`、`DeveloperActions`、`SavedSearches`、设置与 `AITopics/`
  - `Sources/maceverything-mcp` — 零依赖独立 MCP stdio 服务（随 `Everything.app` 打包签名为 `everything-mcp`）
  - `Sources/maceverything-cli` — 命令行扫描、查询校验与单盘/多盘性能基准工具

更多文档：[`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md) · [`docs/AI_TOPICS.md`](./docs/AI_TOPICS.md) · [`docs/LOAD_PERFORMANCE.md`](./docs/LOAD_PERFORMANCE.md) · [`AGENTS.md`](./AGENTS.md)。

---

## 参考项目、核心优势与致谢

**Everything** 深度吸收了**两个优秀开源项目**的设计精华，在极致轻量的原生底层上进一步构建了三层应用语义搜索、低功耗常驻架构与 7 平台 AI 对话工作流：

| 参考仓库 | 借鉴与吸收的设计 | Everything 的进一步超越与优势 |
| --- | --- | --- |
| [**oil-oil/oil-find**](https://github.com/oil-oil/oil-find)<br>原作者 Lin Zhihuang（MIT） | 超紧凑 ~46 B/条目 SoA 索引、`getattrlistbulk` 批量扫描、APFS 双设备与 FSEvents 实时同步、原生 AppKit 轻量底座 | **热查询提速 2×–15×**（64B NEON + C 层融合打分 + O(N) 桶排序 + SWAR/SplitMix64 哈希）、**冷启动拼音首查提速 28×**（编译期 20,992 汉字表）、**三层应用语义搜索与自定义别名**、显式正/倒序排序、可拖拽 1px 混合预览窗格（`⌘P`）+ 一键拷贝路径 + 会话缓存、可点击底部快捷栏、Frecency 常用度置顶、`⌘T`/`⌘E`/`⌘D` 快捷动作、O(1) `appVersion` 与低功耗空闲优化、新增 4 个 AI 平台（Antigravity/Harness/Cursor/OpenCode） |
| [**joshua-wu/MacEverything**](https://github.com/joshua-wu/MacEverything) | `depth:`/`len:`/`parent:`/`ww:`/`wfn:` 扩展过滤语法、实时语法高亮与 Ghost 补全、`F_NOCACHE` 落盘、`__builtin_prefetch` 预取、Unix Socket IPC + 本地 MCP Server | **拒绝引入 GB 级内存 Trigram 倒排索引**，坚持 **~46 B/条目**（35 万文件仅 ~16 MB）；坚持**单文件原子持久化**（`UUID` + `O_EXCL` + 向量化校验）而非复杂多文件 WAL；新增**三层应用语义搜索**、**内置预览窗格**，并将 MCP 扩展至 **AI 对话检索/阅读**与**设置页一键客户端配置** |

- **开源协议**：采用 [**MIT License**](./LICENSE)（`Copyright (c) 2026 Betsy (mali20040111)` & `Copyright (c) 2026 Lin Zhihuang`）。
- **维护与协作**：由 **Betsy（[@mali20040111](https://github.com/mali20040111)）** 与 **Antigravity** 共同打造与维护。

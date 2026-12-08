# Mac Everything (`Mac Everything`)

macOS 原生文件与本地 AI 话题搜索工具（按 `⇧⌘F` 唤起搜索面板），部署目标 macOS 14，面向 Apple 芯片。基于 `oil-oil/oil-find`（MIT）演进，并借鉴 `joshua-wu/MacEverything` 的扩展过滤、搜索高亮/补全与本地 MCP 架构。核心架构、AI 话题与冷启动实测见 `docs/ARCHITECTURE.md`、`docs/AI_TOPICS.md` 与 `docs/LOAD_PERFORMANCE.md`。

## 目录

- `Sources/CMacEverything/`：C 层 ARM64 NEON 64B 展开搜索、融合扫描打分、整词匹配、软件预取、目录批量读取（`getattrlistbulk`）、SWAR+SplitMix64 哈希表、Bloom 过滤、向量化索引校验与名称自然排序比较。
- `Sources/MacEverythingCore/`：扫描、SoA 索引、编译期静态拼音表（`PinyinTable.swift`）、查询解析（含 `depth:`/`len:`/`parent:`/`ww:`/`wfn:`）、多核搜索（O(N) 相关度桶排序 + `ScratchPool` 复用）、FSEvents 实时更新、`F_NOCACHE` 持久化、`FrecencyStore` 常用度加权与更新模块。
- `Sources/MacEverythingApp/`：AppKit 面板、搜索栏语法高亮与 Ghost 补全（`SearchField`）、结果列表、懒加载右侧混合预览窗格（`PreviewPane`）、本地 Unix Socket IPC（`LocalIPCServer`）、MCP 客户端配置（`MCPConfigManager`）、快捷开发者动作（`DeveloperActions`）、收藏查询（`SavedSearches`）、外置磁盘目录、SwiftUI 设置；双语界面文案集中在 `L10n.swift`。
- `Sources/MacEverythingApp/AITopics/`：本地 AI 对话索引、平台分组视图与搜索（Claude、Codex、WorkBuddy、Antigravity、DeepSeek Harness、Cursor、OpenCode 导入器与 SQLite 压缩索引）。
- `Sources/MacEverything/main.swift`：可执行应用入口（更新检查指向 `mali20040111/mac-everything` GitHub Releases）。
- `Sources/maceverything-mcp/`：零依赖独立 MCP stdio 代理二进制（随 `Mac Everything.app` 打包签名）。
- `Sources/maceverything-cli/`：命令行扫描、单盘/多盘性能基准与查询验证工具。
- `Tests/`：核心引擎、应用界面与 Python 脚本测试（含 `benchmark_cold_load.py`）。
- `Resources/`、`scripts/`：应用元数据、图标、拼音表生成、构建、签名与安装脚本。

## 构建、测试、基准与安装

本机已安装 Xcode，可直接运行全量 XCTest、Python 脚本测试、调试隔离校验与 Release 覆盖安装：

```sh
swift test
MACEVERYTHING_FREE=1 swift test
scripts/build-app.sh --debug          # 含 test_debug_launch.py 隔离快照校验
python3 Tests/Scripts/test_open_core.py
python3 Tests/Scripts/test_uninstall.py
scripts/install.sh                    # 编译 release、覆盖安装 /Applications/Mac Everything.app 并自动清理 build/
```

性能回归基准（对本机真实索引只读测试，不修改索引文件）：

```sh
.build/release/maceverything-cli stats --db "$HOME/Library/Application Support/Mac Everything/index.maceverything"
.build/release/maceverything-cli bench --db "$HOME/Library/Application Support/Mac Everything/index.maceverything"
.build/release/maceverything-cli multi-bench --db "$HOME/Library/Application Support/Mac Everything/index.maceverything"
```

## 约定

- 应用使用 Swift 5 语言模式与单个 C target（`CMacEverything`），只使用系统框架，不引入第三方包。
- 扫描、搜索、排序与事件处理热路径使用 Unsafe 指针、SoA 布局与可复用缓冲池，不创建临时 `String`，不逐项堆分配；`IndexStore` 保持低内存占用（目标 ≤ 70 字节/条目）。
- 代码注释使用英文；修改或新增界面文案时同步维护 `L10n.swift` 的中英文对应项。
- 索引文件只保留一份，临时文件用完即删；无完全磁盘访问权限时静默跳过 `EPERM`/`EACCES` 目录。
- 调试版 `--snapshot` 仅在 `DEBUG` 编译，正式版不包含该入口。
- 覆盖安装到 `/Applications/Mac Everything.app` 后须清理项目内 `build/` 产物并注销其 LaunchServices 记录（`scripts/install.sh` 已自动处理），避免系统出现多个同名 `Mac Everything.app`。
- 不提交环境文件、密钥、下载包、索引或构建产物。

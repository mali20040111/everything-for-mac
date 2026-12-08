# Oil Find（个人优化分支 `custom/optimize`）

macOS 原生文件与本地 AI 话题搜索工具（按 `⇧⌘F` 唤起搜索面板），部署目标 macOS 14，面向 Apple 芯片。核心架构与索引不变量见 `docs/ARCHITECTURE.md` 与 `docs/AI_TOPICS.md`。

## 目录

- `Sources/COilFind/`：C 层 ARM64 NEON 64B 展开搜索、融合扫描打分、目录批量读取（`getattrlistbulk`）、SWAR+SplitMix64 哈希表、Bloom 过滤与名称自然排序比较。
- `Sources/OilFindCore/`：扫描、SoA 索引、查询解析、多核搜索（O(N) 相关度桶排序 + `ScratchPool` 复用）、FSEvents 实时更新、持久化、`FrecencyStore` 常用度加权与更新模块。
- `Sources/OilFindApp/`：AppKit 面板、结果列表、右侧混合预览窗格（`PreviewPane`）、快捷开发者动作（`DeveloperActions`）、收藏查询（`SavedSearches`）、外置磁盘目录、SwiftUI 设置；双语界面文案集中在 `L10n.swift`。
- `Sources/OilFindApp/AITopics/`：本地 AI 对话索引与搜索（Claude、Codex、WorkBuddy、Antigravity、DeepSeek Harness 导入器与 SQLite 压缩索引）。
- `Sources/OilFind/main.swift`：可执行应用入口（本分支禁用了官方自动更新检查，避免覆盖本地魔改）。
- `Sources/oilfind-cli/`：命令行扫描、单盘/多盘性能基准与查询验证工具。
- `Tests/`：核心引擎、应用界面与 Python 脚本测试。
- `Resources/`、`scripts/`：应用元数据、图标、构建、签名与安装脚本。

## 构建、基准与安装

本机仅安装 `/Library/Developer/CommandLineTools`（未安装完整 Xcode.app，缺少 `XCTest` 模块），因此本机无法直接运行 `swift test`；修改后使用 Release 编译、调试隔离校验、脚本测试与 `oilfind-cli` 基准做回归验证：

```sh
swift build -c release
scripts/build-app.sh --debug          # 含 test_debug_launch.py 隔离快照校验
python3 Tests/Scripts/test_open_core.py
python3 Tests/Scripts/test_uninstall.py
scripts/install.sh                    # 编译 release、覆盖安装 /Applications/Oil Find.app 并自动清理 build/
```

性能回归基准（对本机真实索引只读测试，不修改索引文件）：

```sh
.build/release/oilfind-cli stats --db "$HOME/Library/Application Support/Oil Find/index.oilfind"
.build/release/oilfind-cli bench --db "$HOME/Library/Application Support/Oil Find/index.oilfind"
.build/release/oilfind-cli multi-bench --db "$HOME/Library/Application Support/Oil Find/index.oilfind"
```

在装有 Xcode 的环境或 CI 中可补跑全量单测：

```sh
swift test
OILFIND_FREE=1 swift test
```

## 约定

- 应用使用 Swift 5 语言模式与单个 C target（`COilFind`），只使用系统框架，不引入第三方包。
- 扫描、搜索、排序与事件处理热路径使用 Unsafe 指针、SoA 布局与可复用缓冲池，不创建临时 `String`，不逐项堆分配；`IndexStore` 保持低内存占用（目标 ≤ 70 字节/条目）。
- 代码注释使用英文；修改或新增界面文案时同步维护 `L10n.swift` 的中英文对应项。
- 索引文件只保留一份，临时文件用完即删；无完全磁盘访问权限时静默跳过 `EPERM`/`EACCES` 目录。
- 调试版 `--snapshot` 仅在 `DEBUG` 编译，正式版不包含该入口。
- 覆盖安装到 `/Applications/Oil Find.app` 后须清理项目内 `build/` 产物并注销其 LaunchServices 记录（`scripts/install.sh` 已自动处理），避免系统出现多个同名 `Oil Find.app`。
- 不提交环境文件、密钥、下载包、索引或构建产物。

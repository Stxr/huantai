# 开发与测试

最低系统为 macOS 14，发布架构为 ARM64。使用 Swift 6 / Xcode 16 或更新工具链，Swift 语言模式为5。

## 结构

- `HuantaiCore`（**零依赖**，`dependencies: []`）：通用会话模型、通用额度与节奏计算引擎（`QuotaModels` / `UsageProjection`）、本地索引与状态持久化（`SessionStore`）、跨源搜索与导航、以及插件注册表 / 配置存储（`plugins.json`）/ 外部 JS/TS 插件宿主。不包含 SQLite 或任何外部产品代码。
- `HuantaiBuiltinPlugins`（依赖 `HuantaiCore` 与系统 `CSQLite`）：默认内置的 11 个插件实现——会话来源（`codex`、`codex-remote`、`deepseek-harness`、`orca`、`alma`）、会话增强（`botmux`、`orca`）、额度来源（`codex-quota`、`agy-quota`）及扩展开关（`local-web`、`feishu-bot`、`task-hooks`），以及 Codex/AGY/Botmux/DSH/Orca/Alma 各自的扫描器、打开器与客户端。
- `HuantaiApp`：AppKit 菜单栏与浮窗，SwiftUI 列表、动态多插件额度视图、插件管理与设置页、Toast 及任务音效 Hook 管理。
- `HuantaiWeb`（仅依赖 `HuantaiCore`）：仅监听本机的 HTTP 服务与通用详情界面，按 `usage.providers` 动态渲染所有内置与外部额度插件。
- `HuantaiFeishu`（仅依赖 `HuantaiCore`）：App/CLI 共用的飞书机器人配置、长连接、通用多额度看板卡片与账号配对。
- `ht`：共享 Core、BuiltinPlugins 与 Feishu 的命令行入口（含 `ht plugin` 管理子命令）。

不依赖第三方 Swift 包。SQLite 仅在 `HuantaiBuiltinPlugins` 中通过系统模块链接，App 使用系统的 AppKit、SwiftUI、Carbon 和 ServiceManagement。

## 插件系统与外部插件宿主

- `PluginRegistry` 负责管理所有已注册的内置插件与已启用的外部插件，提供统一的会话扫描、会话增强、正文搜索、URL 校验/打开与额度聚合入口。
- `PluginConfigStore` 以原子写入维护 `<HUANTAI_HOME>/plugins.json`（0600 权限），统一管理内置插件开关、预设（`all` / `essentials`）、各插件 `options`（包括内置来源的自定义 `home` 目录与 `codex-remote` 的 SSH `targets`）以及外部插件清单。
- `ExternalPluginHost` 通过短生命周期子进程执行外部 JS/TS 插件：优先使用本机 `bun`，不可用时自动回退至 `node`（对 `.ts`/`.mts` 启用 `--no-warnings --experimental-strip-types`），也可通过 `HUANTAI_PLUGIN_RUNTIME` 覆盖。插件内 `console.log` 重定向至 `stderr`，严格隔离 JSON 协议输出。
- `ExternalPluginInstaller` 支持从本地文件、本地目录、`github:owner/repo` / Git URL 及 `npm:<pkg>` 安装插件至 `<HUANTAI_HOME>/plugins/<id>/`。完整协议见[插件架构与开发指南](plugins.md)。

DeepSeek Harness 的 Zstandard 记录通过已有 Node.js 24+ 的内置解码器、本机官方桌面客户端的 Electron 运行时或已安装的 zstd 只读解压，不启动 Harness 服务，也不触发会话迁移。普通 JSONL 不需要解码运行时；压缩解码缺失或失败会显示具体来源不可读状态。

可选任务 Hook 由 `TaskHookManager` 管理：受 `task-hooks` 内置扩展插件开关与任务音效总开关控制，实际安装范围为总开关与 `plugins.json` 中已启用内置来源（`codex`、`deepseek-harness`）及其目录选项的交集。来源更新先同步 Hook，再刷新索引，索引读取失败不会阻止停用 Hook；忙碌期间的来源更新串行执行，不丢弃。Codex 按命令精确合并/移除 `UserPromptSubmit`、`Stop`、`Interrupt`，保留其他配置；回调只提交转录路径，不保存提示或回复。独立 `CodexTaskMonitor` 增量监听生命周期，避免历史补播与同轮重复提醒。当前 Codex 0.160.1 的失败任务会持久化为带 `error` 的 `task_complete`，必须检查该字段；不能只按事件名播放完成音效，也不能用工具非零退出或手动中断冒充任务失败。

DeepSeek Harness 使用官方 `session/event` 的 `turn/start`、`turn/end`，通过机器级 `cordis.patch.yml` 插入随 App 分发的 `HuantaiDSHHook.mjs`，支持共享该数据目录的 CLI / 桌面 profiles。插件只写状态、会话/轮次标识、来源目录与时间戳，不读取或保存正文。`completed` 对应完成，`error` / `blocked` / `max-tokens` 对应失败，`aborted` / `interrupted` 静默；子 agent 不单独提醒。启动与重新勾选不补播旧信号，短任务按时间排序，终态去重。移除标记块时保留其他 patch 原文，现有 YAML 用官方运行时的 `!!js` 方言校验，损坏配置不覆盖。来源取消先持久化 gate，已加载的插件与该来源排队音效也立即停用；其他来源保留扫描偏移和播放队列，不丢失进行中任务的终态。清理失败保留路径以重试。

默认音频随 App 放入 `Contents/Resources/CodexSounds`，本地构建与 ARM64 发布脚本均包含这份资源。用户音效在状态目录的 `codex-hooks/sounds` 中平铺为 `started.mp3`、`completed.wav`、`failed.wav`；首次准备后不补回已删除音频，播放前重新解析文件。早期子目录自动迁移，同名自定义文件优先，旧音频另存为 previous 文件。三段来源与上游许可声明随 README 保留。

## DSH 精确跳转

[DSH 会话跳转桥](https://github.com/Stxr/dsh-session-bridge)在独立仓库维护，包名为 `@stxr/dsh-session-bridge`，是可供多个本机应用复用的 Cordis Host/Client bundle，安装到 DSH desktop profile。Host 在自有动态端口注册本机桥接入口，向 `<DSH_HOME>/huantai-bridge/desktop.json` 原子发布独立令牌和实例信息；发现记录为0600，目录为0700。换台 Core 校验来源目录、权限、endpoint 和响应身份，唤起应用后等待至多15秒；不读取 DSH Cookie 或账号凭据。App、CLI、Web 共用 `SourceOpening`，仅收到目标 `opened` 确认才报告精确成功。

Client 只在桌面主页面启动，等待 Session/Workspace 基线，先加载历史，再检查请求有效性与归档状态，取消尚未完成的工作区导航并通过 `uiWorkspace.openSession` 选中目标，核对 `mainView` 后回执。Host 对请求去重、过期和并发取代，断线不重放过期跳转。0.2.2-rc.1 的 Host `connection.rpc.handle` 存在 `webServer` 注入错误，因此插件通过自有路由适配公开 RPC JSON 信封，仍由 `connection.admit` 执行页面认证；Client 保持使用公开 `connection.rpc.call`。

插件不需构建或第三方依赖；在插件目录运行 `node --test tests/*.test.js`。Swift 端测试包含真实 loopback HTTP fixture、重定向拒绝和响应体上限。协议、安装步骤及限制见[插件说明](https://github.com/Stxr/dsh-session-bridge#readme)。

## 本地构建

```bash
./scripts/build.sh
./scripts/run-demo.sh
./bin/ht --help
```

本地构建产物位于 `build/换台.app`，开发状态在 `.local/state/`；二者均被 Git 忽略。`run-demo.sh` 默认读取真实本机数据，名称不代表启用了演示数据。

## 检查

```bash
./scripts/test.sh
xcrun swift-format lint --strict --recursive Package.swift Sources Tests
bash -n scripts/*.sh bin/ht
```

测试创建独立的合成数据库、JSONL 和偏好域，不需要真实账户或网络。增量扫描测试检查未变化日志的零读取与追加字节边界，不使用机器相关的性能阈值。原生布局检查常规/小视口中的单一滚动区域、固定尺寸和可达末端；状态测试将登录项的系统服务注入，避免注册测试污染系统设置。

合成原生交互检查：

```bash
python3 scripts/make-ui-fixture.py .local/ui-fixture
HUANTAI_TEST_MODE=1 \
HUANTAI_CODEX_HOME="$PWD/.local/ui-fixture/codex" \
HUANTAI_BOTMUX_HOME="$PWD/.local/ui-fixture/botmux" \
HUANTAI_DSH_HOME="$PWD/.local/ui-fixture/dsh" \
HUANTAI_HOME="$PWD/.local/ui-fixture/state" \
./scripts/run-demo.sh --review
```

目标目录必须不存在，脚本不会覆盖已有数据。测试模式禁止真实账户刷新，不保存或复用生产启动目录配置。`--review` 使用与菜单栏浮窗相同的生产组件。

测试模式未明确提供 DeepSeek Harness 目录时采用隔离空目录，避免展示真实会话。

## 数据处理

内置 Codex 插件默认读取 `state_5.sqlite` 元数据及允许目录下的 JSONL。SQLite 只读打开；日志只提取可见 AI 回复时间与最多320字符的最后回复短预览，不保存完整对话。过滤用户、分析和工具内容，软链接不能越过允许路径。

收藏和完成状态保存在换台自己的状态文件中，不删除或归档来源会话。缓存使用文件标识、大小、修改时间和解析版本失效；完整行后的游标支持追加读取，截断或替换回退全量扫描。

额度由各个已启用的额度插件（如内置 `codex-quota`、`agy-quota` 或外部私有 Token Plan 插件）分别只读获取，统一汇总为 `UsageSummary.providers` 并保存在 `usage.json`。单个插件失败时保留该插件的上次缓存并标明状态，不影响其他插件刷新。

## 公开内容

源码、合成测试、开发/发布脚本及 `docs/public/` 属于公开项目。运行状态、数据库、日志、签名凭据、历史审阅文档和设计记录保留本地，不进入 Git 提交或发布包。公开提交使用 GitHub 的 noreply 地址。

## 远端与单会话 Token

`RemoteCodexReader` 以参数数组启动系统 SSH，将路径作为 Base64 JSON 传入固定 Python 只读程序；不把目录拼入 shell 命令。`RemoteCodexScanner` 合并并发读取、限制同步频率、保留断线缓存，网络请求在 Store 文件锁外执行。远端身份由主机和数据目录的 SHA-256 加原始线程 ID 组成，与显示名称、本机会话隔离。

远端与本机读取遵守相同目录边界：拒绝符号链接索引；日志解析后的真实路径必须仍在配置根目录的 `sessions` 或 `archived_sessions` 下，目录符号链接不能扩大读取范围。

`SessionTokenUsageScanner` 与远端 Python 提取器复用 Codo 的统计语义：最新累计采样、压缩后上下文失效、未知不补零、最多 8 MiB 尾部扫描。测试通过合成 SQLite / JSONL 验证两端一致、目录逃逸、重命名标题、断线缓存及配置隔离，不依赖真实主机或账户。

## 应用图标与安装镜像

`./scripts/packaging/artwork.sh <输出目录>` 用 macOS AppKit 生成与项目 Logo 一致的图标和 Retina 安装背景。`build.sh` 与 `release.sh` 自动打包 `Huantai.icns`，Info.plist 通过 `CFBundleIconFile` 引用。

发布脚本调用 `scripts/packaging/dmg.sh`：创建临时可写镜像，保存 640×400 的 Finder 安装布局（左侧应用、右侧 Applications、背景拖拽引导），然后压缩并验证 DMG。需要登录 macOS 图形会话及 Finder 自动化权限；布局未写入时打包失败，不生成默认空白安装窗口。安装磁盘不启动应用，用户拖入 Applications 后再运行。

工具链需要兼容模式时，可设置 `HUANTAI_BUILD_SYSTEM=native`；默认仍使用 SwiftPM 默认构建系统。

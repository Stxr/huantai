# 版本日志

## v0.3.0 · 2026-12-25

- **纯插件化架构重构**：`HuantaiCore` 剥离全部外部依赖与产品耦合（`dependencies: []`），将 Codex、AGY、Botmux、DeepSeek Harness、Orca、Alma、远端 SSH Codex、本地 Web、飞书看板与任务音效 Hook 封装为 11 个默认内置插件（`HuantaiBuiltinPlugins`），统一由 `<HUANTAI_HOME>/plugins.json` 管理。
- **外部 JS/TS 插件宿主与私有 Token Plan 支持**：新增 `ht plugin` 全套管理命令（`list`/`add`/`rm`/`on`/`off`/`options`/`test`/`builtin`/`preset`/`dump`）与 App「设置 → 插件管理」界面，支持通过本地文件、目录、`github:owner/repo` 或 `npm:<pkg>` 安装外部 JS/TS 插件（Bun 优先 / Node >= 22.6 兜底），无需修改换台源码即可接入公司私有 Token Plan 或内部会话来源。
- **多插件通用额度与余额安全线**：菜单栏圆环、浮窗额度页签、`ht usage`、本机 Web 详情与飞书看板卡片全面支持任意内置与外部额度插件（含 AGY 5 小时次级窗口、Codex Credits 及私有 Token Plan 余额与今日安全线）。
- **新增会话来源与检索体验**：新增 Orca 工作区/终端实时监听与伴生桥接、Alma Hooks 同步、会话正文深度搜索及启动缓存加速。
- **Agent 入门与插件开发文档**：新增仓库根目录 `AGENTS.md`、面向 AI Coding Agent 的 `docs/public/agent-guide.md` 及可运行私有 Token Plan 插件示例 `examples/plugins/private-token-plan/`。

[完整 Diff：v0.2.6 → v0.3.0](https://github.com/Stxr/huantai/compare/v0.2.6...v0.3.0)

macOS 14+／Apple Silicon；安装包采用临时签名，未 Apple 公证。

## v0.2.6 · 2026-11-10

- 修复本机 Botmux 静默轮询回复刷新会话排序和预览的问题，忽略 `BOTMUX_NOTHING_TO_SEND`、旧版 `BOTMUX_NO_REPLY` 及重复静默标记。
- 本机与 SSH 远端采用一致的静默标记过滤规则，保留正常正文中对标记的说明。
- 升级后自动重新扫描旧回复缓存，恢复最后一次实际回复的时间和预览，保留收藏与完成状态。
- 包含此前的会话正文深度搜索、日期筛选和远端会话支持改进。

macOS 14+／Apple Silicon；安装包采用临时签名，未 Apple 公证。

## v0.2.5 · 2026-10-18

- 新增飞书机器人看板，私聊 `/status` 查看额度与会话，支持搜索、筛选和原卡翻页。
- 新增 `ht bot create` 扫码创建与自动绑定，支持中断恢复，并修复内置 CLI 与 App 的状态目录共享。
- 新增近 1 日、3 日、7 日或全部消息筛选，按 AI 最后回复时间过滤列表及快捷键导航。
- 今日参考改为从官方周重置时刻起按 24 小时分配并结转，校正参考标记，重置卡临近到期显示红色角标。
- Toast 缩短为 1.5 秒并支持悬停暂停，缩小面板、使用半透明背景，保留 15 秒完成快捷键窗口。
- 会话打开失败时继续尝试后续项，避免快捷键导航停在失效来源。
- Botmux 缺少话题 ID 时通过 `lark-cli` 只读补查，支持本机与 SSH 远端来源。
- 新增原生应用图标、引导式 DMG 和 App 内置 `ht` 安装入口，支持 Zsh、Bash 与 Fish。

[完整 Diff：v0.2.3 → v0.2.5](https://github.com/Stxr/huantai/compare/v0.2.3...v0.2.5)

macOS 14+／Apple Silicon；安装包采用临时签名，未 Apple 公证。

## v0.2.3 · 2026-10-11

- 新增 SSH 远端 Codex 来源，支持独立目录、后台同步、断线缓存和跨主机会话状态隔离。
- 新增按远端独立配置的 Botmux 开关，启用后关联飞书聊天／话题，关闭后停止读取并清理自动路由。
- 新增单会话累计 Token、上下文窗口及占用比例，压缩后等待新采样，未知用量不补零。
- 整理设置页：全部快捷键集中分组，来源与同步状态分区，说明和远端配置按需展开。
- 新增 CLI 远端同步与移除命令，以及自定义 Botmux 目录支持。
- 修复远端符号链接越界读取，拒绝符号链接索引并限制日志真实路径。

[完整 Diff：v0.2.0 → v0.2.3](https://github.com/Stxr/huantai/compare/v0.2.0...v0.2.3)

macOS 14+／Apple Silicon；安装包采用临时签名，未 Apple 公证。

## v0.2.0 · 2026-10-06

- 新增 `⌘⇧Z` 连续撤回完成，并返回对应会话。
- 新增官方 DeepSeek Harness 会话索引、压缩记录读取和原生应用唤起。
- 新增来源开关与数据目录设置，切换后刷新并保留个人状态。
- 新增默认关闭的任务音效 Hook，支持 Codex／DeepSeek Harness 与自定义音频。
- 修复新版 Codex 额度读取，支持发现桌面客户端内置 CLI。
- 新增独立 Token Pet：12级成长、USB／BLE、会话跳转及三档亮度／麦克风门槛。
- 更新 README 原生界面截图、使用指南和发布说明。

[完整 Diff：v0.1.0 → v0.2.0](https://github.com/Stxr/huantai/compare/v0.1.0...v0.2.0)

macOS 14+／Apple Silicon；安装包采用临时签名，未 Apple 公证。

<div align="center">

<img src="docs/public/images/wordmark.svg" alt="换台 Huantai — 像换台一样切换窗口。" width="100%">

**像换台一样切换窗口。**

插件化 AI 会话聚合 · 多 Token Plan 额度圆环 · 全局快捷键 · 原生 SwiftUI

<img src="docs/public/images/platforms.svg" alt="macOS 14+ · Apple Silicon ARM64 · Swift 6 · v0.3.0" width="460">

<br><br>

**[下载 Mac ARM64 版](https://github.com/Stxr/huantai/releases/latest)** &nbsp; · &nbsp; [使用指南](docs/public/usage.md) &nbsp; · &nbsp; [插件开发](docs/public/plugins.md) &nbsp; · &nbsp; [Agent 入门手册](docs/public/agent-guide.md) &nbsp; · &nbsp; [从源码构建](#从源码构建)

</div>

<br>

<table>
  <tr>
    <td align="center"><strong>深色，专注当前任务</strong></td>
    <td align="center"><strong>浅色，清晰一眼可见</strong></td>
  </tr>
  <tr>
    <td><img src="docs/public/images/sessions-dark.png" alt="换台深色会话列表：额度、回复预览、收藏与完成" width="430"></td>
    <td><img src="docs/public/images/sessions-light.png" alt="换台浅色会话列表" width="430"></td>
  </tr>
</table>

<p align="center"><sub>截图由当前原生界面组件渲染，使用示例会话与额度；不含真实对话或账户数据。</sub></p>

## 一键换台，继续你的思路

写代码、做设计、跑脚本，几个 AI 会话常常同时进行。换台把它们放进同一个列表：最近回复排在前面，收藏留住重点，完成后继续下一项。

| | 换台能做什么 |
| --- | --- |
| 🪟 **会话聚合** | 默认汇总 Codex、Botmux、DeepSeek Harness 与 Orca 会话；Codex、飞书支持标题直达，DeepSeek Harness / Orca 支持伴生桥接跳转（Orca 托管的 Codex 会话优先跳往 Orca），来源可在设置中配置。 |
| 💬 **回复预览** | 两行预览快速找回上下文，按 AI 最后一条可见回复的时间排序。 |
| 📱 **飞书看板** | 用 `ht bot create` 扫码创建机器人，私聊 `/status` 查看额度、筛选会话与翻页。 |
| ⌨️ **键盘导航** | 打开浮窗、上一个 / 下一个、历史后退 / 前进，常用动作都有全局快捷键。 |
| ⭐ **收藏与完成** | 收藏重要任务，默认隐藏已完成项；需要时随时查看与恢复。 |
| ◔ **额度一瞥** | 菜单栏圆环显示每日建议或每周剩余，颜色与参考点提示当前节奏；支持内置与外部 JS/TS 私有 Token Plan 插件。 |
| 🔌 **插件架构** | 核心与外部集成解耦：Codex、AGY、DSH、Orca、Alma、Botmux、飞书看板与本地 Web 均以默认内置插件提供，可按需开关；支持 `ht plugin add` 接入公司私有 Token Plan 或自定义会话来源（见[插件指南](docs/public/plugins.md)）。 |
| 🧩 **三个入口** | 原生 App、`ht` CLI、本机 Web 详情共用索引、收藏、完成状态与插件配置。 |

切换会话后，屏幕角落的 Toast 显示当前位置，不抢焦点。在成功打开后的 **15 秒内**按 `⌘⇧D`，就能完成当前任务并进入下一项。按 `⌘⇧Z` 撤回最近一次完成并返回该会话，可连续撤回，不受15秒限制。鼠标点击收藏或完成只修改状态。

列表顶部的时钟按钮支持近 1 日、3 日、7 日或全部消息，按 AI 最后回复时间筛选，快捷键导航同步使用筛选结果。

设置 → 会话来源可分别开关 Codex、[官方 DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 与 Orca，并选择数据目录。DeepSeek Harness 默认读取 `~/.dsh`，支持普通和 Zstandard 压缩会话；Orca 默认读取 `~/Library/Application Support/Orca`，托管的 Codex 会话优先跳转到 Orca，安装仓库内 [Orca 会话跳转桥](plugins/orca-session-bridge/README.md) 后可直达 Git worktree、文件夹工作区与终端窗格（未安装插件时 Git worktree 与终端自动回退到 `orca` CLI）。安装独立仓库的 [DSH 会话跳转桥](https://github.com/Stxr/dsh-session-bridge)到 DSH 的 desktop profile 后，点击、快捷键换台和撤回完成都会定位到对应普通会话，并在历史加载后确认结果；插件未就绪时显示原因。

设置 → 会话来源 → 远端 Codex 支持添加、编辑和移除 SSH 主机，远端目录与本机来源独立。会话列表同时展示累计 Token、上下文与窗口占用；统计口径与连接条件见[使用指南](docs/public/usage.md#远端-codex-与会话用量)。

## 让额度变得直观

![菜单栏额度图标：蓝色结转、绿色参考、红色低额度与每周参考点](docs/public/images/menu-bar-modes.png)

<p align="center"><sub>生产图标放大预览，数值为示例；数字始终保持系统文字色。</sub></p>

**每日建议**允许未用参考额度结转，数字可以超过 100%。圆环超过 100% 为蓝色，10% 至 100% 为绿色，低于 10% 为红色。

**每周剩余**用绿色显示余量，用红色标出超过当日参考的消耗，外侧圆点标示当日建议保留的位置。偏爱简洁，也可以切回原来的 Logo。

浮窗顶部可按需切换各个已启用的额度插件（内置 Codex、AGY，或外部接入的公司私有 Token Plan），展示重置日期、次级窗口、可用重置卡数量与逐张期限。当插件返回余额（如 Codex Credits 或私有 Token 余额）时，浮窗会单独列出余额；在「设置 → 同步与状态 → 账户额度」选好最后可用日，即可查看今日至少预留与今日可用额度。

## 调成你的工作方式

<table>
  <tr>
    <td><img src="docs/public/images/settings-dark.png" alt="深色设置：统一的登录启动、主题和菜单栏选项" width="430"></td>
    <td><img src="docs/public/images/settings-light.png" alt="浅色设置：系统主题与连续设置页面" width="430"></td>
  </tr>
</table>

一个连续滚动的设置页，集中调整登录启动、系统 / 浅色 / 深色主题、菜单栏图标与快捷键。开机运行和图标选项使用统一的勾选样式，选择后即刻生效。

可选的任务音效默认关闭，开启后支持 Codex 和 DeepSeek Harness，按“会话来源”勾选的来源安装 Hook，取消勾选时移除对应 Hook。任务开始、完成或失败时播放红警 EVA 提示音。设置里提供音效文件夹入口，直接替换 `started`、`completed`、`failed` 对应音频即可，无需重启。详情见[使用指南](docs/public/usage.md#设置与登录启动)。

| 默认快捷键 | 动作 |
| --- | --- |
| `⌘⌥,` | 打开 / 关闭浮窗 |
| `⌘⇧↑` / `⌘⇧↓` | 上一个 / 下一个会话 |
| `⌘⇧\` | 第一个会话 |
| `⌘⇧←` / `⌘⇧→` | 打开历史的后退 / 前进 |
| `⌘⇧D` | 成功打开会话后 15 秒内，完成并切换下一项 |
| `⌘⇧Z` | 撤回最近一次完成，并返回该会话 |

## 现在开始

支持 **Apple Silicon（ARM64）与 macOS 14 及以上**。

1. 从 [Releases](https://github.com/Stxr/huantai/releases/latest) 下载 `huantai-v0.3.0-macos-arm64.dmg`。
2. 打开 DMG，沿箭头将左侧「换台」拖入右侧 Applications（应用程序）。
3. 从“应用程序”打开换台，然后推出安装磁盘。升级时先退出旧版，再拖入替换；已有设置会保留。
4. 点击菜单栏圆环，或按 `⌘⌥,` 开始换台。

本版采用临时签名，尚未进行 Apple Developer ID 签名和公证。会话可读取本机 Codex 数据，或在设置中添加 SSH 远端；额度读取需要已安装且已登录的 `codex` CLI。Botmux 关联和飞书跳转需要对应的本机数据与客户端，来源不可用时会显示具体状态。

### DeepSeek Harness：安装精确跳转插件

**在换台中精确打开 DeepSeek Harness 会话，必须额外安装 [DSH 会话跳转桥](https://github.com/Stxr/dsh-session-bridge)。** 插件在独立仓库维护，可供其他本机应用复用；安装到 DSH 的 **desktop profile**，目前已验证 DSH **0.2.2-rc.1**。换台与 DSH 的数据目录须一致，默认都是 `~/.dsh`。

先安装[官方 DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)，再在它的桌面会话中将下面这句话发给 AI：

```text
请帮我安装 DSH 会话跳转桥：先阅读 https://github.com/Stxr/dsh-session-bridge 的 README，再用 plugin_manager 将推荐的 Git 版本安装到 desktop profile，按返回结果处理重启并检查桥接是否就绪。
```

AI 会按照插件仓库说明安装固定 Git 版本；若选择本地目录安装，须保留对应目录。打开换台中的普通 DSH 会话或使用换台快捷键，即可定位到对应会话；归档会话需先恢复，子会话暂不支持。

### 终端也能换台

安装 App 后，在设置 → 命令行工具中点击“安装 / 检查 ht”，或复制安装命令到终端执行。工具安装到 `~/.local/bin`，自动配置 Zsh、Bash 或 Fish 的 PATH；新开终端运行 `ht --help`。CLI 随 App 升级，无需另下压缩包。也可从同一 Release 下载独立 ARM64 CLI 压缩包。

```bash
ht list                          # 最近的未完成会话
ht list --favorites --json       # 收藏列表，供脚本使用
ht query 搜索                    # 按标题或目录查找
ht open <会话ID或唯一前缀>         # 打开对应来源
ht complete <会话ID>              # 完成任务
ht reopen <会话ID>                # 恢复为未完成
ht usage refresh --json          # 刷新所有已启用插件的额度摘要
ht plugin builtin                # 查看与开关默认内置插件
ht plugin add ./examples/plugins/private-token-plan  # 安装外部 JS/TS 插件
ht plugin test company-token-plan # 试运行插件并校验返回结构
ht bot create --name 换台状态助手  # 扫码创建并绑定飞书机器人
```

Web 详情随 App 运行，访问 `http://127.0.0.1:18784/`，查看筛选、连接状态与会话详情。

飞书机器人创建后，打开 CLI 输出的聊天链接，发送 `/bind 配对码`，再发 `/status` 查看卡片。保持换台 App 运行，卡片即可筛选与翻页；只有已配对账号在对应私聊中能查看。详情见[飞书机器人看板](docs/public/feishu-bot.md)。

## Token 宠物

[pets](pets/README.md) 是独立的 ESP32-C3 宠物应用：从账户或本地日志摄入 Token，支持一次领养、12级成长、USB／BLE 同步、最近会话跳转，以及声音触发互动和三档设备设置。需要另行启动本机服务并刷入固件，Mac 安装包仍是换台会话管理工具。

## 原生、轻巧，数据留在本机

Swift + AppKit + SwiftUI，核心模块 `HuantaiCore` 零外部依赖；内置插件按需链接系统 SQLite，外部 JS/TS 插件由本机 Bun 或 Node.js 在独立短生命周期子进程中运行。

本机会话每 **5 秒**扫描，显式配置的远端每 **30 秒**通过 SSH 只读同步，额度每 **5 分钟**更新。未变化日志复用缓存，追加日志增量读取；仅保留最后一条可见 AI 回复的短预览，最多 320 字符，不读取认证文件、不保存完整对话。Web 服务只监听 `127.0.0.1`。

默认状态目录为 `~/Library/Application Support/huantai`，可通过 `HUANTAI_HOME` 覆盖。开发启动脚本与 `bin/ht` 使用工程 `.local/state/`；App 会记住明确指定的目录，登录启动时继续复用。

## 从源码构建

需要 Mac ARM64、Swift 6 / Xcode 16 或更新工具链。

```bash
./scripts/build.sh
./scripts/run-demo.sh
./bin/ht list
```

<details>
<summary><strong>测试与 ARM64 打包</strong></summary>

```bash
./scripts/test.sh
xcrun swift-format lint --strict --recursive Package.swift Sources Tests
./scripts/release.sh v0.3.0
```

发布脚本只构建 ARM64，输出 DMG、CLI 压缩包与 SHA-256 校验文件到 `dist/`。运行数据、构建缓存、账户日志及内部审阅记录不进入仓库或发布包。

</details>

---

<div align="center">

[使用指南](docs/public/usage.md) · [插件指南](docs/public/plugins.md) · [Agent 入门手册](docs/public/agent-guide.md) · [开发与测试](docs/public/development.md) · [发布流程](docs/public/releasing.md) · [截图来源](docs/public/images/README.md)

<sub>本仓库暂未添加开源许可证。</sub>

</div>

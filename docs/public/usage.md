# 使用换台

## 会话列表

启动后点击菜单栏图标打开浮窗，点击标题在已安装的 Codex 或飞书客户端中打开对应会话；DeepSeek Harness 会话直接唤起官方应用。原生浮窗的搜索默认深度匹配标题、目录、用户提问和正式回答，覆盖所有日期（包括归档历史）；搜索期间忽略日期筛选，清空关键词后恢复原范围。Botmux 通过 CLI 直接发送的回答会从已确认成功的发送事件中提取正文，未发送成功的命令和普通工具日志不作为回答。正文在后台搜索，本机结果先显示，SSH 远端结果随后补齐；不可读来源会显示提示。搜索覆盖未收藏、已完成和未完成会话；清空关键词后恢复原收藏、完成状态和日期筛选。星标筛选收藏项，完成状态筛选查看已完成项。收藏和鼠标完成不会自动打开下一会话。

默认同时读取 Codex、[官方 DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness/blob/master/README.zh.md) 与 Orca。设置 → 会话来源可分别开关来源、选择数据主目录或恢复默认目录。Codex 默认 `~/.codex`，DeepSeek Harness 默认 `~/.dsh`，Orca 默认 `~/Library/Application Support/Orca`；配置保存后立即刷新，重启继续沿用。关闭来源不会清除收藏或完成状态；更换目录不会继承旧目录的缓存记录。

在「设置 → 会话来源」勾选 Alma，换台会在 `~/.config/alma/hooks.json` 注册内置命令 `ht hook alma`，无需插件。打开已有对话即可同步，点击列表项可返回对应会话。换台仅保存最近 500 个会话的标题、状态、活动时间、模型、工具名、用量和会话 ID，不保存消息正文或工具参数。列表中的运行状态与手动完成标记相互独立。取消勾选会移除换台注册的命令并隐藏列表项，保留本机快照。

Orca 从 `agent-session-domain.db` 只读索引当前打开的聊天标签页，并优先把 Orca 托管的 Codex 会话归属到 Orca（点击或快捷键换台时优先跳到 Orca，不产生重复条目）。安装本仓库的 [Huantai Session Bridge](../../plugins/orca-session-bridge/README.md) 插件后，可同步文件夹工作区路径与实时终端代理，并通过本机鉴权桥接直接切换 Git worktree、文件夹工作区和终端窗格；未安装插件时，Git worktree 与终端会自动回退到 `orca` CLI。手动配置的裸 `orca://open` 只唤起 Orca 应用；带参数的精确链接由换台内部处理。

DeepSeek Harness 从 `sessions/<项目>/<会话>/session[.vN].jsonl[.zstd]` 读取标题、目录及真实可见 AI 回复，按回复事件的毫秒时间排序，与 Codex 共用列表、收藏和完成状态。压缩读取可使用 Node.js 24+、本机官方桌面客户端的运行时或已安装的 zstd。当前核验的格式为 v0 至 v4，未知代际和不可读记录会提示，不以旧代际冒充当前记录。打开或切换 DeepSeek Harness 会话，需要将[DSH 会话跳转桥](https://github.com/Stxr/dsh-session-bridge)安装到官方桌面应用的 **desktop profile**（初版兼容 0.2.2-rc.1）。换台先唤起应用，再提交会话 ID 和数据目录，等待目标历史加载并核对主窗口选择；成功后 Toast 显示“已切换会话”，撤回完成显示“已返回会话”，此时才建立15秒内的完成窗口。插件未安装、窗口未就绪、会话归档、加载失败或超时会显示原因；归档会话须先在 DSH 中恢复。初版支持普通会话，子会话暂不支持。手动配置的裸 `dsh://open` 保留只唤起应用的行为；带参数的精确链接由换台内部处理，不作为 DSH 通用系统深链接。

列表按最后一条可见 AI 回复倒序，包含进度与最终回复。没有可见回复的会话排在末尾；文件修改时间、用户输入或任务派发不代替 AI 回复时间。远端 BotMux 会话还会读取与该会话关联的 `turn-sends` 成功发送记录，补齐通过 `botmux send` 发出的回复；`BOTMUX_NOTHING_TO_SEND` 静默标记不计为回复。

顶部时钟按钮展开消息时间滑块，支持近 1 日、3 日、7 日或所有消息，默认所有。限定日期时，时钟右上角显示蓝色天数角标（1、3、7）；选择所有后恢复普通时钟。范围按最后一条 AI 回复距今的连续 24 小时计算；限定日期时不显示没有 AI 回复时间的会话。选择自动保存，与搜索、收藏、完成状态筛选叠加，也用于快捷键换台。

会话通过换台成功打开后的15秒内，`⌘⇧D` 标记当前项完成并打开下一条。屏幕角落的 Toast 展示本次跳转，1.5秒后自动消失，鼠标悬停时暂停计时，完成快捷键仍可在15秒窗口内使用；失效或来源打开失败时不建立新的完成窗口，并继续尝试后续会话。快捷键可在设置中修改、关闭或恢复默认。

`⌘⇧Z` 撤回本次运行中最近一次由原生快捷键或鼠标完成的会话，将其恢复为未完成并返回该会话；连续按可依次撤回，不受15秒限制，当前搜索或收藏筛选不会阻止返回。撤回记录仅在本次运行中保留，重启后清空；CLI/Web 的完成动作不加入原生撤回记录。

## 远端 Codex 与会话用量

设置 → 会话来源 → 远端 Codex 中填写名称、SSH 主机（配置别名或 `user@host`）和远端 Codex 数据目录，然后添加。已有目标支持编辑和移除；`~/.codex` 中的 `~` 在远端展开，也可以填写绝对路径。远端配置不依赖本机 Codex 开关或数据目录，不会自动发现主机。

连接使用系统 SSH 配置，需预先完成主机指纹确认并能免交互登录；远端需安装 Python 3。App 每 30 秒后台只读同步，单次读取最多等待 20 秒，不阻塞本机会话刷新。断线时保留上次缓存并显示状态；移除目标后，其会话从列表移除。相同会话 ID 在不同主机或数据目录中独立保存收藏、完成状态。

每个远端可独立开启「此远端使用 Botmux」，新建时默认关闭；开启后才显示并要求填写 Botmux 数据目录（默认 `~/.botmux/data`）。关闭时只读取 Codex，不读取 Botmux，并移除缓存中的自动飞书路由，显式设置的来源链接继续保留。已有配置保留原来的启用行为。远端 Botmux 会话读取所配置的数据目录，通过 `cliSessionId` 关联并标记为 Botmux。点击标题按聊天/话题元数据打开飞书；兼容 SQLite 会话库及旧 JSON 存储，同一存储优先 SQLite。缺少有效 ID 或关联多个不同目标时提示配置来源链接，不从标题猜测，也不把缺失话题链接降级为群聊。

其他远端会话通过带 `hostId=remote-ssh-discovered:<SSH 主机>` 的 Codex 原生链接在本机客户端打开；需在本机 Codex 中接入同一 SSH 主机。会话若被另一进程占用，或属于尚未加载的子代理，仍受 Codex 的恢复限制，需要回到原运行入口或父会话处理。也可右键设置已核验的来源链接。

本机和远端 Codex 会话显示累计 Token 与上下文/窗口，沿用 Codo 的统计口径：取最新 `token_count` 的 `total_token_usage.total_tokens`，不累加历史采样；上下文取 `last_token_usage.input_tokens`，包含缓存输入。占用达到 65% / 85% 时分别显示橙色/红色。上下文压缩后显示 `↻`，直到新采样到达；缺失数据显示 `—`，不当作零。悬停可查看采样时间和说明。

用量最多读取日志末尾 8 MiB，本机未变化文件复用缓存；远端回复预览也限于这段尾部。窗口内没有相应事件时保持未知，不回传完整对话或认证文件。账户额度仍由本机已登录 Codex 提供，不与单会话 Token 混算。

## 菜单栏与额度

设置 → 通用与外观 → 菜单栏图标提供三种显示：

- 每日建议剩余：从官方周重置时间起，每 24 小时算一天，分配周额度的 1/7。例如 12:58 重置后，第一天持续到次日 12:58，跨午夜不会增加额度。本周未用部分结转，累计最多为整周额度；官方开始新周后，按新的周期和已用量重新计算，不带入旧周消耗。菜单栏按一天建议量归一化，数字可超过100%。圆环最多画满一圈；超过100%蓝色，10%至100%绿色，低于10%红色。
- 每周剩余：绿色表示周剩余，红色表示超过当日参考的已消耗额度，外侧参考点标示截至当日结束建议保留的周额度。
- 原 Logo：使用系统原生模板图标。

数字保持菜单栏的原生文字颜色；空间足够时居中，否则放在圆环旁边。悬停查看更准确的数值和来源。未知数据显示问号，周期过期等待刷新，不伪造零剩余。

账户额度由已启用的额度插件提供（内置 `codex-quota`、`agy-quota`，以及通过 `ht plugin add` 安装的外部私有 Token Plan 插件），每 5 分钟自动刷新，设置中也可手动刷新。菜单栏与浮窗可分别选择跟踪任意已启用额度插件的轨道；没有新增登录、授权或重置卡消费行为。重置卡数量角标默认绿色；已知的可用卡在未来 72 小时内到期时显示红色。卡片期限的缺失、未知、不过期与明细不完整分别显示。

### 额度余额与今日安全线

当任意额度插件返回余额信息（如 Codex Credits 余额或公司私有 Token Plan 的剩余 Token 余额）时，浮窗、Web 详情和 `ht usage` 会单独显示余额与单位。数字四舍五入到整数，大于零且不足 1 时显示 `<1`。没有余额数据时隐藏这一行，明确返回零时显示 0。`ht usage refresh --json` 输出统一结构 `providers[].tracks[].balance`（包含 `amount`、`unit`、`unlimited`）。重置卡数量和有效期单独显示。

在「设置 → 同步与状态 → 账户额度」打开「显示余额今日安全线」，选择最后可用日。浮窗、Web 和默认目录下的 `ht usage` 会显示「今日至少留」和「今日还能用」。例如今天首次读到 900 Credits，含今天还剩 3 天，今天就至少留 600。余额降到 750 时，今天还能用 150。

换台用本机每天首次读到的余额按剩余自然日均分，包含今天和所选日期。给后续天数预留的余额当天固定，显示时向上取整。最后一天可以用完。新一天首次成功刷新后重新计算。余额每 5 分钟更新，接近安全线时可手动刷新。离线导入、刷新失败或日期已过时不显示今天的建议。

最后可用日只保存在本机（`quotaBalanceLastDay`）。若到期当天零点就无法使用，请选前一天。日初余额按本机用量缓存记录，同一天切换账户时请留意它仍可能来自之前的账户。

## 插件管理与私有 Token Plan

换台的会话来源（`codex`、`codex-remote`、`botmux`、`deepseek-harness`、`orca`、`alma`）、额度来源（`codex-quota`、`agy-quota`）和扩展能力（`local-web`、`feishu-bot`、`task-hooks`）全部以默认内置插件形式运行，统一由 `<HUANTAI_HOME>/plugins.json` 管理。

在「设置 → 插件管理」或通过 `ht plugin` CLI，你可以：
- 切换内置插件预设：`all`（全部）或 `essentials`（精简，仅保留核心会话与额度插件，关闭 Web、飞书机器人和任务音效）；
- 单独启用或关闭任意内置或外部插件；
- 安装公司内部私有 Token Plan 或自定义会话来源插件（支持本地 `.ts`/`.js`/`.mjs` 文件、目录、`github:owner/repo` 和 `npm:<pkg>`），配置插件选项并一键试运行。

详细协议、CLI 用法与私有 Token Plan 示例见[插件架构与开发指南](plugins.md)。

## 设置与登录启动

设置为单页连续滚动，依次为快捷键、通用与外观、插件管理、任务音效、会话来源、同步与状态。全部快捷键集中在同一卡片中，按打开换台、切换会话、完成与撤回分组；使用说明和远端配置可按需展开。

通过齿轮或换台激活时的 `⌘,` 进入设置。设置和列表共用当前浮窗，返回按钮或 Esc 回到列表；录入快捷键时，Esc 先取消录入。

设置 → 通用与外观 → 开机运行，点击整行注册或取消 macOS 登录启动。登录 Mac 后 App 仅驻菜单栏。待系统允许时，设置会显示对应提示和「打开登录项设置」入口；系统中的实际状态是开关依据。

设置 → 任务音效 → 启用任务 Hook，默认关闭。开启后，换台运行时为本机 Codex 和 DeepSeek Harness 的任务开始、完成和失败播放提示音，两个来源共用同一个音效文件夹。支持范围跟随“会话来源”的勾选：勾选来源会安装对应 Hook，取消勾选会移除它并停止对应提醒；切换数据目录也会迁移 Hook。音效总开关关闭时，勾选来源仍可读取会话，不会安装 Hook。

已有的其他 Hook 和 DeepSeek Harness 用户设置会保留，关闭时只移除换台条目。Codex 新会话会加载 Hook，如提示需要信任，可在 `/hooks` 中审阅。DeepSeek Harness 使用官方 CLI / 桌面客户端共享的数据主目录；插件随配置热加载，启动时加载配置的 profile 在下次启动时生效。手动中断、历史中断修复和普通工具报错不播放失败音效。

点击「打开音效文件夹」即可替换音乐，目录里直接放 `started.mp3`（Building）、`completed.wav`（Construction Complete）、`failed.wav`（Unit Lost）。保留 `started`、`completed`、`failed` 文件名，扩展名可改为 wav、mp3、aiff、aif、m4a 或 caf；每种状态只保留一个音频，无需重启。删除对应文件即可静音该状态。默认音频来自 [RA2 EVA Commander](https://github.com/zenvor/openpeon-ra2-eva-commander)，来源与上游声明的 CC-BY-NC-4.0 信息随文件夹一起提供。

## 飞书机器人看板

运行 `ht bot create` 扫码创建并自动绑定机器人，或在设置 → 飞书机器人中复制当前目录对应的创建命令、手工绑定已有机器人。配对后私聊发送 `/status` 查看额度与会话；卡片可筛选日期、收藏、完成状态并翻页，点击标题跳转到已有来源链接。支持随时解绑，也可通过 `ht bot` 配置和运行。完整步骤见[飞书机器人看板](feishu-bot.md)。

## CLI

```bash
ht plugin builtin                 # 查看内置插件状态
ht plugin on|off <插件ID>         # 开关任意内置或外部插件
ht plugin preset essentials|all   # 切换精简/全部内置插件预设
ht plugin add <路径|github:...|npm:...> # 安装外部 JS/TS 插件
ht plugin options <插件ID> '{"key":"value"}'
ht plugin test <插件ID>           # 试运行并校验插件输出
ht plugin dump                    # 查看当前 plugins.json 完整生效结果
ht config remote-add build-box user@example '~/.codex'
ht config remote-add bot-box user@example '~/.codex' '~/.botmux/data' # 指定目录即启用 Botmux
ht config remote-sync             # 等待远端同步并显示状态
ht config remote-remove build-box
ht list
ht list --favorites --json
ht query 关键词
ht open <会话ID或唯一前缀> --dry-run
ht favorite <会话ID> on
ht complete <会话ID>
ht list --completed
ht reopen <会话ID>
ht usage refresh --json
```

已编译的 CLI 默认使用 `~/Library/Application Support/huantai`。`HUANTAI_HOME`、`HUANTAI_CODEX_HOME` 和 `HUANTAI_BOTMUX_HOME` 分别覆盖状态、Codex 和 Botmux 目录；所有插件开关、目录选项与远端目标统一保存在 `<HUANTAI_HOME>/plugins.json`。源码中的 `bin/ht` 是开发启动包装，默认状态为工程 `.local/state/`；使用开发 App 时，两者共享这份数据。

`HUANTAI_DSH_HOME` 覆盖 DeepSeek Harness 数据主目录，未指定时读取 `DSH_HOME` 或 `~/.dsh`；`HUANTAI_ORCA_HOME` 覆盖 Orca 数据目录（默认 `~/Library/Application Support/Orca`）。设置中保存的目录优先于环境默认；App、CLI、Web 共用来源开关与目录配置。

Web 详情位于 `http://127.0.0.1:18784/`，随 App 运行，提供筛选、详情和状态操作。远端目标通过设置或 CLI 显式配置，不自动发现 SSH 主机。

## 当前边界

会话索引与原生链接依赖本机客户端的数据和协议。Codex 路由为 `codex://threads/<UUID>`；Botmux 话题需要有效的聊天和话题 ID，缺少时保留具体失败原因。周额度百分比和 Credits 余额分别计算。每日建议与 Credits 安全线只供规划使用，无法据此推算官方日限额或剩余 Token 数。

## 安装 ht 命令行工具

DMG 内的 App 已包含 ht。将 App 拖入“应用程序”后，打开设置 → 命令行工具，点击“安装 / 检查 ht”，或复制安装命令到终端执行。安装到 `~/.local/bin/ht`，链接至应用内的 CLI，后续随 App 升级。安装器支持 Zsh、Bash 和 Fish，配置对应 Shell 的 PATH；修改已有配置前会生成备份。新开终端后运行 `ht --help`。

安装器不会覆盖其他工具占用的 ht。若需要撤销，删除 `~/.local/bin/ht`，并移除 Shell 配置中 `# Huantai CLI` 下方的 PATH 配置（Fish 为 `conf.d/huantai-cli.fish`）。

### Botmux 话题链接补查

本机和 SSH 远端 Botmux 记录缺少话题 ID 时，换台会参照 Codo，使用本机已安装、已登录的 `lark-cli im +messages-mget --as user` 查询根消息。补查在后台批量执行，成功后随列表刷新生效；失败每 30 秒最多重试一次，不自动登录，也不阻塞列表。需要当前飞书用户有权读取对应消息。

换台只在自己的数据目录保存 `botmux-topics.json`（消息 ID 到话题 ID 的映射），不保存消息正文或凭据，不修改 Botmux 程序或会话数据库。已有有效话题链接和手动来源映射优先。

# 换台插件架构与开发指南

> **如果你是 AI Coding Agent（或打算让 Agent 帮你接入公司私有 Token Plan / 自定义会话来源），请优先阅读结构化契约与执行手册：[Agent 入门与插件开发手册](agent-guide.md)。**

换台（Huantai）采用**核心 + 内置默认插件 + 外部 JS/TS 插件宿主**的分层架构（设计理念参考 [Magpie](https://github.com/yetone/magpie)）：

- **`HuantaiCore`（核心层，零依赖）**：仅保留统一会话模型、通用额度与节奏计算引擎、本地索引/收藏/完成状态、插件注册表与 JS/TS 插件宿主；`Package.swift` 中 `dependencies: []`，不包含 SQLite 或任何外部产品的硬编码依赖。
- **`HuantaiBuiltinPlugins`（默认内置插件）**：现有所有集成（Codex、AGY、Botmux、DeepSeek Harness、Orca、Alma、远端 SSH Codex，以及本地 Web、飞书机器人、任务音效 Hook）均实现同一套插件协议并作为默认内置插件注册，可按需单独开关或通过预设切换。
- **外部 JS/TS 插件**：任何公司内部私有 Token Plan、内部 Agent/IDE 会话来源，都可以写一个独立的 `.ts` / `.js` / `.mjs` 文件、本地目录、Git 仓库或 npm 包，通过 `ht plugin add` 或 App 设置页安装，无需改动或重新编译换台。

---

## 插件管理 CLI（`ht plugin`）

```bash
ht plugin [list] [--json]                         # 列出已安装的外部插件
ht plugin add <本地路径|github:owner/repo|npm:包名>  # 安装外部 JS/TS 插件
ht plugin rm <插件 ID>                             # 移除外部插件
ht plugin on|off <插件 ID>                         # 启用或关闭任意插件（内置或外部）
ht plugin options <插件 ID> ['{"key":"val"}'|clear] # 查看或设置插件配置项
ht plugin test <插件 ID> [--json]                  # 试运行插件并校验返回结构
ht plugin builtin [on|off <插件 ID>] [--json]      # 查看或开关默认内置插件
ht plugin preset essentials|all                    # 切换内置插件预设（精简 / 全部）
ht plugin dump [--json]                            # 查看完整 plugins.json 生效结果与来源
```

### 默认内置插件清单

| 插件 ID | 类别 | 说明 | `essentials` 预设 | `all` 预设 |
| --- | --- | --- | --- | --- |
| `codex` | 会话来源 | 本机 Codex 只读会话索引与 `codex://` 跳转 | 开 | 开 |
| `codex-remote` | 会话来源 | 远端 SSH Codex / Botmux 只读同步 | 开 | 开 |
| `botmux` | 会话增强 | 关联本机 Botmux 数据库与飞书直达链接 | 开 | 开 |
| `deepseek-harness` | 会话来源 | DeepSeek Harness 会话索引与桥接跳转 | 开 | 开 |
| `orca` | 会话来源 + 增强 | Orca 工作区索引与托管 Codex 路由 | 开 | 开 |
| `alma` | 会话来源 | Alma Hooks 实时同步（按需开启） | 关 | 关 |
| `codex-quota` | 额度来源 | Codex 周额度、Credits 余额与重置卡 | 开 | 开 |
| `agy-quota` | 额度来源 | AGY CLI Gemini / Claude & GPT 额度 | 开 | 开 |
| `local-web` | 扩展模块 | 本机只读 Web 详情（`127.0.0.1:18784`） | 关 | 开 |
| `feishu-bot` | 扩展模块 | 飞书私聊 `/status` 看板机器人 | 关 | 开 |
| `task-hooks` | 扩展模块 | 任务开始/完成/失败音效 Hook | 关 | 开 |

---

## 编写外部 JS/TS 插件

### 运行时要求

外部插件由本机 **Bun**（优先）或 **Node.js**（推荐 >= 22.6，原生支持 `.ts` 类型剥离）在独立短生命周期子进程中运行；可用环境变量 `HUANTAI_PLUGIN_RUNTIME` 指定解释器路径。插件内的 `console.log` 会自动重定向到 stderr，不会破坏 JSON 通信协议。

### 1. 私有 Token Plan（额度插件）

单个 `.ts` 或 `.mjs` 文件即可：

```ts
export const manifest = {
  id: 'acme-token-plan',
  name: 'Acme Token Plan',
  version: '0.1.0',
  description: '公司内部私有 Token Plan 额度监控',
  capabilities: ['quota'],
  optionsSchema: [
    { key: 'endpoint', label: '接口地址', type: 'string', required: true },
    { key: 'tokenEnv', label: '令牌环境变量', type: 'string', default: 'ACME_TOKEN' },
  ],
};

export async function fetchQuota(ctx) {
  const token = process.env[ctx.options.tokenEnv || 'ACME_TOKEN'];
  const res = await fetch(ctx.options.endpoint, {
    headers: { Authorization: `Bearer ${token}` },
  });
  const data = await res.json();

  return {
    name: 'Acme Plan',
    status: 'Acme 内部接口实时读取',
    tracks: [
      {
        id: 'coding',
        name: 'Coding 额度',
        windows: [
          {
            id: 'weekly',
            label: '周额度',
            usedPercent: data.weeklyUsedPercent, // 也支持 remainingPercent 或 remainingFraction
            windowDurationMins: 10080,
            resetsAt: data.weeklyResetAt,        // ISO-8601 字符串或 Unix 秒/毫秒
            isPrimary: true,
          },
          {
            id: '5h',
            label: '5h',
            usedPercent: data.fiveHourUsedPercent,
            windowDurationMins: 300,
            resetsAt: data.fiveHourResetAt,
          },
        ],
        balance: {
          label: 'Token 余额',
          amount: data.remainingM,
          unit: 'M',
          unlimited: false,
        },
      },
    ],
  };
}
```

安装后，该插件会自动出现在：
1. 浮窗顶部额度切换胶囊（动态 Tab）
2. 设置 → 通用与外观 → 菜单栏额度来源（支持圆环、每日结转参考与 Tooltip）
3. 余额今日安全线（插件返回 `balance` 且设置「最后可用日」后自动按剩余自然日计算每日安全线）
4. `ht usage` / `ht usage refresh`（及 `--json`，按 `providers` 数组输出）
5. 本机 Web 详情页（动态渲染所有额度插件卡片）与飞书看板卡片

完整可运行示例见 [examples/plugins/private-token-plan](../../examples/plugins/private-token-plan/README.md)。

### 2. 自定义会话来源插件

```ts
export const manifest = {
  id: 'internal-ide',
  name: 'Internal IDE',
  version: '0.1.0',
  capabilities: ['sessionSource'],
  openSchemes: ['myide'],
};

export async function scanSessions(ctx) {
  return {
    status: '已连接（1 个会话）',
    sessions: [
      {
        id: 'thread-001', // 换台会自动加上 "<pluginId>:" 命名空间前缀
        title: '重构支付网关',
        cwd: '/Users/dev/payments',
        source: 'Internal IDE',
        machine: '本机',
        lastAIReplyAt: new Date().toISOString(),
        lastAIReplyPreview: '已完成拆分并通过单测。',
        openURL: 'myide://session/thread-001',
        statusBadge: '运行中',
      },
    ],
  };
}

export async function searchSessions(ctx, query) {
  return { matchingIDs: ['thread-001'], warnings: [] };
}

// 可选：未导出时，换台会用 NSWorkspace 打开已声明的 openSchemes 链接
export async function openSession(ctx, { url }) {
  return { ok: true };
}
```

### 目录 / Git / npm 包结构

除了单文件外，也支持目录、Git 仓库（`github:owner/repo`）和 npm 包（`npm:<pkg>`）：
- 入口解析顺序：`huantai-plugin.json` 的 `entry`/`main` → `package.json` 的 `huantai.entry` / `main` → `index.ts` / `index.mjs` / `index.js` / `src/index.ts`。
- 插件安装在 `<HUANTAI_HOME>/plugins/<plugin-id>/`，所有内置与外部插件配置统一保存在 `<HUANTAI_HOME>/plugins.json`。

---

## 配置文件（`plugins.json`）与 App 设置

App、CLI 与 Web 共用 `<HUANTAI_HOME>/plugins.json`（权限 0600），不再维护旧版分散的来源配置文件：

```json
{
  "api": "1.0",
  "preset": "all",
  "builtins": {
    "codex": { "enabled": true, "options": { "home": "/custom/codex" } },
    "codex-remote": { "enabled": true, "options": { "targets": [] } },
    "alma": { "enabled": false }
  },
  "plugins": [
    {
      "id": "company-token-plan",
      "name": "Company Token Plan",
      "version": "1.0.0",
      "capabilities": ["quota"],
      "enabled": true,
      "source": "/path/to/private-token-plan",
      "entry": "index.ts",
      "options": { "endpoint": "https://llm.internal/quota" }
    }
  ]
}
```

在 App 中可通过「设置 → 插件管理」可视化切换预设（`all` / `essentials`）、开关内置与外部插件、安装本地或远程插件、编辑 JSON 配置项、试运行并打开插件目录。

## 安全与隔离边界

- **命名空间隔离**：外部会话来源插件返回的会话 ID 会自动附加 `<pluginId>:` 前缀，收藏、完成状态与缓存不会与内置或其他插件冲突。
- **链接校验**：核心层一律拒绝 `javascript:`、`data:`、`file:`、`vbscript:`、`blob:`、带用户凭据/端口/片段或控制字符的链接，仅放行已启用插件在 `openSchemes` 中声明的协议。
- **短生命周期子进程**：每次调用由 `ExternalPluginHost` 以独立子进程执行并施加超时上限，避免插件异常阻塞主界面或影响其他插件刷新。

# 换台（Huantai）Agent 入门与插件开发手册

> **读者定位**：本手册专为 AI Coding Agent（Claude Code、Codex、Antigravity、Cursor 等）编写。所有协议、字段与命令均与源码 1:1 严格对齐，按本手册执行即可一次性完成私有 Token Plan 接入、自定义会话来源开发或插件运维，无需猜测或试错。

---

## 0. 第一步：30 秒环境探测

在编写或安装插件前，先执行以下只读命令确认 CLI 路径、插件运行时（Bun / Node）与当前状态目录：

```bash
# 确认 ht 可执行文件（优先使用已安装的 ht；在仓库内开发时可用 ./bin/ht）
command -v ht || ls -la ./bin/ht

# 查看当前生效配置、数据目录路径与检测到的 JS/TS 运行时
ht plugin dump --json
```

关键检查项：
- 返回 JSON 中的 `runtime` 非空（需要 `bun` 或 `node >= 22.6`；若未检测到，提醒用户安装 Bun/Node 或设置 `HUANTAI_PLUGIN_RUNTIME`）。
- `file` 字段即当前生效的 `plugins.json` 绝对路径，插件源码会被安装到同级 `plugins/<plugin-id>/` 目录。
- **验证安全准则**：测试插件时优先使用临时 `HUANTAI_HOME` 沙盒目录，验证通过后再安装到用户的实际目录。

---

## 1. 场景 A：接入公司私有 Token Plan（最常见任务）

### 什么时候用
用户希望在换台的**菜单栏圆环、浮窗顶部额度页签、`ht usage`、本机 Web 详情与飞书看板**中看到公司内部模型网关或自建 Token Plan 的配额与余额，且**不需要修改换台 Swift 源码**。

### 精确协议契约（TypeScript / ESM）

> **运行时兼容性铁律**：Node `--experimental-strip-types` 仅支持**可擦除类型语法**。**禁止使用** TS `enum`、`namespace`、构造函数参数属性（`constructor(public x: number)`）与装饰器；请使用标准 ESM + `interface`/`type` 注解，即可同时零构建运行于 Bun 与 Node >= 22.6。

```ts
// 插件运行上下文（由 ExternalPluginHost 注入）
export interface PluginContext {
  pluginId: string;
  options: Record<string, unknown>; // 来自 plugins.json 中该插件的 options
  dataDir: string;                  // 当前 HUANTAI_HOME 绝对路径
  now: string;                      // ISO-8601 当前时间
}

export interface PluginOptionField {
  key: string;
  label: string;
  type: 'string' | 'number' | 'boolean' | 'path' | 'secret';
  description?: string;
  required?: boolean;
  default?: string | number | boolean;
}

export interface PluginManifest {
  id: string;           // 必填：全局唯一小写 slug，如 "acme-token-plan"
  name: string;         // 必填：UI 展示名，如 "Acme Token Plan"
  version?: string;     // 默认 "0.1.0"
  description?: string;
  capabilities: Array<'quota' | 'sessionSource' | 'sessionEnricher' | 'extension'>;
  openSchemes?: string[];
  optionsSchema?: PluginOptionField[];
}

export interface QuotaWindowInput {
  id: string;                    // 例如 "weekly" | "5h" | "monthly"
  label: string;                 // 例如 "周额度" | "5h" | "月额度"
  // 以下三选一即可（宿主自动归一化为 0..100 的 usedPercent）：
  usedPercent?: number;          // 0..100
  remainingPercent?: number;     // 0..100
  remainingFraction?: number;    // 0..1
  windowDurationMins?: number;   // 分钟数：周=10080，日=1440，5h=300，30天=43200
  resetsAt: string | number;     // ISO-8601 字符串，或 Unix 秒 / 毫秒（别名为 resetTime / resetAt）
  isPrimary?: boolean;           // true 表示主进度条 & 菜单栏圆环跟踪此窗口
}

export interface QuotaBalanceInput {
  label?: string;                // 例如 "Token 余额" / "Credits" / "剩余预算"
  amount?: number | null;        // 非负数值（别名 balance）；unlimited=true 时可省略
  unit?: string | null;          // 例如 "M" / "USD" / "积分"
  unlimited?: boolean;
  supportsDailyReserve?: boolean;// true 时允许用户在设置中选择“最后可用日”计算今日安全线
}

export interface QuotaTrackInput {
  id: string;                    // 轨道 ID，如 "default" / "coding" / "pro"
  name: string;                  // 轨道名称
  subtitle?: string | null;
  windows?: QuotaWindowInput[];
  balance?: QuotaBalanceInput | null;
  resetCount?: number | null;    // 可选：重置卡数量
  resetCredits?: Array<{ expiresAt?: string | number | null; expirationKnown?: boolean }> | null;
}

export interface FetchQuotaResult {
  name?: string;                 // 覆盖 UI 展示名
  status?: string;               // 简短状态说明，如 "网关实时读取"
  source?: string;               // 来源标识，默认 "plugin:<id>"
  observedAt?: string | number;  // 默认当前时间
  tracks: QuotaTrackInput[];     // 支持多模型组 / 多配额轨道
}
```

> 宿主也支持单轨道简写（直接返回 `{ name, status, windows, balance }`）以及 `export default { manifest, fetchQuota }` 写法，但推荐始终使用明确的 `tracks: [...]` 与命名导出。

### 推荐生产级模板（含超时、脱敏与鉴权）

新建目录（例如 `~/huantai-plugins/acme-token-plan/`），放入两个文件：

**1) `huantai-plugin.json`**
```json
{
  "id": "acme-token-plan",
  "name": "Acme Token Plan",
  "version": "1.0.0",
  "description": "公司内部模型网关配额与余额监控",
  "entry": "index.ts",
  "capabilities": ["quota"],
  "optionsSchema": [
    { "key": "endpoint", "label": "配额接口 URL", "type": "string", "required": true },
    { "key": "tokenEnv", "label": "令牌环境变量名", "type": "string", "default": "ACME_LLM_TOKEN" }
  ]
}
```

**2) `index.ts`**
```ts
export const manifest = {
  id: 'acme-token-plan',
  name: 'Acme Token Plan',
  version: '1.0.0',
  description: '公司内部模型网关配额与余额监控',
  capabilities: ['quota'] as const,
  optionsSchema: [
    { key: 'endpoint', label: '配额接口 URL', type: 'string', required: true },
    { key: 'tokenEnv', label: '令牌环境变量名', type: 'string', default: 'ACME_LLM_TOKEN' },
  ],
};

interface Context {
  pluginId: string;
  options: Record<string, unknown>;
}

export async function fetchQuota(ctx: Context) {
  const endpoint = typeof ctx.options.endpoint === 'string' ? ctx.options.endpoint.trim() : '';
  if (!endpoint) {
    throw new Error('请先配置 endpoint：ht plugin options acme-token-plan \'{"endpoint":"https://..."}\'');
  }

  const tokenEnv =
    typeof ctx.options.tokenEnv === 'string' && ctx.options.tokenEnv.trim()
      ? ctx.options.tokenEnv.trim()
      : 'ACME_LLM_TOKEN';
  const token = process.env[tokenEnv];
  if (!token) {
    throw new Error(`环境变量 ${tokenEnv} 未设置，无法请求私有配额接口`);
  }

  // 注意：宿主对 fetchQuota 的总超时为 20 秒，fetch 建议设置 10~12 秒超时
  const res = await fetch(endpoint, {
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: 'application/json',
    },
    signal: AbortSignal.timeout(10_000),
  });
  if (!res.ok) {
    // 禁止把原始响应体中的凭据或敏感 header 打印进错误信息
    throw new Error(`网关请求失败（HTTP ${res.status}）`);
  }

  const data = (await res.json()) as {
    weeklyUsedPercent: number;
    weeklyResetAt: string | number;
    fiveHourUsedPercent?: number;
    fiveHourResetAt?: string | number;
    balanceM?: number;
  };

  const windows: Array<Record<string, unknown>> = [
    {
      id: 'weekly',
      label: '周额度',
      usedPercent: data.weeklyUsedPercent,
      windowDurationMins: 10080,
      resetsAt: data.weeklyResetAt,
      isPrimary: true,
    },
  ];
  if (data.fiveHourUsedPercent != null && data.fiveHourResetAt != null) {
    windows.push({
      id: '5h',
      label: '5h',
      usedPercent: data.fiveHourUsedPercent,
      windowDurationMins: 300,
      resetsAt: data.fiveHourResetAt,
    });
  }

  return {
    name: 'Acme Plan',
    status: '公司网关实时读取',
    tracks: [
      {
        id: 'default',
        name: 'Coding Plan',
        windows,
        balance:
          typeof data.balanceM === 'number'
            ? {
                label: 'Token 余额',
                amount: data.balanceM,
                unit: 'M',
                unlimited: false,
                supportsDailyReserve: true,
              }
            : null,
      },
    ],
  };
}
```

### 确定性安装与验收闭环

```bash
# 1. 安装（自动校验 manifest 并复制到 <HUANTAI_HOME>/plugins/acme-token-plan/）
ht plugin add ~/huantai-plugins/acme-token-plan

# 2. 写入非敏感配置项（令牌名通过 tokenEnv 引用环境变量，切勿写入真实密钥）
ht plugin options acme-token-plan '{"endpoint":"https://llm-gateway.internal/v1/quota","tokenEnv":"ACME_LLM_TOKEN"}'

# 3. 试运行并检查结构化 JSON 输出（验证 tracks / primaryWindow / balance 均已正确解析）
ht plugin test acme-token-plan --json

# 4. 触发全量额度刷新，确认进入共享 usage.json
ht usage refresh --json
```

**成功判据**：
- `ht plugin test acme-token-plan --json` 退出码为 `0`，返回 JSON 中 `quota.tracks` 非空且 `windows` 中存在 `isPrimary: true` 的有效窗口（`resetsAt` 为合法未来时间）。
- `ht usage refresh --json` 的 `providers` 数组中包含 `pluginID === "acme-token-plan"`。
- 如修改了插件源码，重新执行一次 `ht plugin add <路径>` 覆盖安装并再跑 `ht plugin test`。

---

## 2. 场景 B：接入自定义会话来源插件（内部 Agent / IDE）

### 精确协议契约

```ts
export interface ExternalSessionInput {
  id: string;                     // 必填：插件内唯一 ID（宿主自动加 "<pluginId>:" 前缀）
  title: string;                  // 必填：会话标题
  cwd?: string;                   // 工作目录
  source?: string;                // 显示来源名，默认 manifest.name
  machine?: string;               // 默认 "本机"
  lastAIReplyAt?: string | number | null; // ISO-8601 或 Unix 时间戳，用于全局排序
  lastAIReplyPreview?: string | null;     // 最多保留 320 字符；严禁返回完整对话
  openURL?: string | null;        // 协议必须在 manifest.openSchemes 中声明！
  openUnavailableReason?: string | null;
  statusBadge?: string | null;    // 例如 "运行中" / "等待输入"（最多 80 字符）
  statusDetail?: string | null;   // 补充状态说明（最多 160 字符）
}

// 必须导出（超时 15s）
export async function scanSessions(ctx: PluginContext): Promise<{
  status?: string;
  sessions: ExternalSessionInput[];
}>;

// 可选：支持浮窗正文深度搜索（超时 15s）
export async function searchSessions(
  ctx: PluginContext,
  query: string
): Promise<{ matchingIDs: string[]; warnings?: string[] }>;

// 可选：自定义打开动作（超时 10s）。不导出时宿主自动通过 NSWorkspace 打开已校验的 openURL
export async function openSession(
  ctx: PluginContext,
  payload: { url: string }
): Promise<{ ok: boolean; error?: string }>;
```

### 最小可用示例

```ts
export const manifest = {
  id: 'internal-agent',
  name: 'Internal Agent',
  version: '1.0.0',
  description: '读取公司自研 Agent 的本地会话列表',
  capabilities: ['sessionSource'] as const,
  openSchemes: ['myagent'], // 必须声明，否则 openURL 会被安全过滤器清空！
};

export async function scanSessions() {
  return {
    status: '已连接（1 个会话）',
    sessions: [
      {
        id: 'sess-42',
        title: '排查订单超时',
        cwd: '/Users/dev/order-service',
        source: 'Internal Agent',
        machine: '本机',
        lastAIReplyAt: new Date().toISOString(),
        lastAIReplyPreview: '已定位连接池耗尽原因并给出修复方案。',
        openURL: 'myagent://session/sess-42',
        statusBadge: '已完成',
      },
    ],
  };
}

export async function searchSessions(_ctx: unknown, query: string) {
  return { matchingIDs: query.includes('订单') ? ['sess-42'] : [], warnings: [] };
}
```

验收闭环：
```bash
ht plugin add ~/huantai-plugins/internal-agent
ht plugin test internal-agent --json
ht list --json | grep "internal-agent:sess-42"
```

---

## 3. 场景 C：插件运维与排障速查表

### 常用管理命令

```bash
ht plugin builtin                         # 列出 11 个默认内置插件状态
ht plugin builtin off agy-quota           # 关闭不需要的内置插件
ht plugin preset essentials               # 切换精简预设（关闭 local-web / feishu-bot / task-hooks）
ht plugin preset all                      # 切换完整预设
ht plugin list --json                     # 查看已安装的外部插件
ht plugin on|off <plugin-id>              # 启用 / 停用任意插件
ht plugin options <plugin-id>             # 查看当前配置项
ht plugin options <plugin-id> '{"k":"v"}' # 整体设置配置项（JSON 对象）
ht plugin options <plugin-id> clear       # 清空配置项
ht plugin test <plugin-id> --json         # 试运行并校验协议
ht plugin dump --json                     # 输出完整 plugins.json 生效来源与运行时
ht plugin rm <plugin-id>                  # 移除外部插件及其安装目录
```

### 常见故障速查

| 现象 / 报错 | 根因 | 解决方案 |
| --- | --- | --- |
| `请安装 bun 或 node` | 宿主在 PATH 与常见目录中未找到 `bun`/`node` | 安装 Bun 或 Node >= 22.6，或设置 `HUANTAI_PLUGIN_RUNTIME=/abs/path/to/node` |
| Node 运行 `.ts` 报语法错误 | 使用了 `enum`、`namespace` 或构造函数 `public` 参数属性 | 改为纯可擦除 TS（`const` 对象 + `as const`、`interface`/`type`），或安装 Bun |
| `openURL` 在 `ht list --json` 中变成 `null` | `manifest.openSchemes` 未声明该协议，或 URL 含 `user:pass@`/控制字符/黑名单协议 | 在 `manifest.openSchemes` 中加入小写协议名（如 `["myide"]`）并重新 `ht plugin add` |
| 窗口被静默丢弃（`windows: []`） | `resetsAt` 无法解析为有效日期，或 `usedPercent`/`remainingPercent`/`remainingFraction` 全缺失，或 `windowDurationMins <= 0` | 检查时间格式（推荐 ISO-8601 UTC 字符串）与百分比字段为有限数值 |
| `ht plugin test` 超时 | 单次调用超过上限（`fetchQuota` 20s、`scanSessions`/`searchSessions` 15s、`openSession` 10s） | 给内部 `fetch` 加 `AbortSignal.timeout(10_000)`，避免挂起 |
| 改了插件文件但没生效 | `ht plugin add` 会将插件**复制**到 `<HUANTAI_HOME>/plugins/<id>/` | 修改源码后需重新执行 `ht plugin add <源目录>` 覆盖安装 |
| `console.log` 调试看不到输出 | 宿主自动将 `console.log/info/debug` 重定向到 `stderr` 以保护 JSON `stdout` | 正常现象；出错时错误详情会取自 `stderr` 或抛出 `new Error(...)` |
| App 里看不到刚用 `ht` 装的插件 | 开发版 `./bin/ht` 默认指向 `.local/state/`，而正式 App 指向 `~/Library/Application Support/huantai` | 对比 `ht plugin dump --json` 中的 `file` 字段，或显式传一致的 `HUANTAI_HOME` |

---

## 4. 场景 D：给人类用户的「一键交给 Agent」Prompt 模板

如果你是人类用户，可以直接把下面任意一段复制到你的 AI Agent（Claude Code / Codex / Antigravity / Cursor）：

### 接入公司私有 Token Plan
```text
请先阅读本仓库的 docs/public/agent-guide.md 和 examples/plugins/private-token-plan/index.ts。
然后帮我编写一个换台外部额度插件，接入我们公司的 Token Plan 接口：
- 插件 ID：<your-plan-id>
- 接口地址：<https://...>
- 鉴权方式：从环境变量 <YOUR_ENV_VAR> 读取 Bearer Token
- 返回字段说明：<粘贴一段脱敏后的 API 响应示例 JSON>

要求：
1. 不要修改任何 Swift 源码，纯外部 JS/TS 插件实现；
2. 不要把真实 Token 写进文件或 plugins.json；
3. 安装到换台并运行 `ht plugin test <your-plan-id> --json` 验证通过后把结果发我。
```

### 接入自定义内部 Agent 会话来源
```text
请先阅读本仓库的 docs/public/agent-guide.md。
帮我编写一个换台外部 sessionSource 插件，从 <本地目录或 API> 读取会话列表，声明 openSchemes 为 ["<scheme>"]，
安装并通过 `ht plugin test <plugin-id> --json` 和 `ht list --json` 验证通过。
```

export const manifest = {
  id: 'company-token-plan',
  name: 'Company Token Plan',
  version: '1.0.0',
  description: '公司内部私有 Token Plan 额度插件示例（无需修改换台源码即可集成内部配额接口）',
  capabilities: ['quota'],
  optionsSchema: [
    {
      key: 'endpoint',
      label: '内部额度接口地址',
      type: 'string',
      required: false,
      description: '例如 https://llm-gateway.internal.company.com/api/v1/quota',
    },
    {
      key: 'tokenEnv',
      label: '认证令牌环境变量名',
      type: 'string',
      default: 'COMPANY_TOKEN_PLAN_KEY',
      description: '从环境变量读取 Bearer Token，避免明文落盘',
    },
    {
      key: 'planName',
      label: '套餐显示名称',
      type: 'string',
      default: '内部 Coding Plan',
    },
  ],
};

interface PluginContext {
  pluginId: string;
  options: Record<string, unknown>;
  dataDir: string;
  now: string;
}

/**
 * 换台每 5 分钟（或用户手动点击刷新 / 运行 `ht usage refresh`）调用此函数。
 * 可自由请求公司内部网关、SSO Cookie、内部 CLI 或本地文件，返回标准化轨道与窗口即可。
 */
export async function fetchQuota(ctx: PluginContext) {
  const endpoint = typeof ctx.options.endpoint === 'string' ? ctx.options.endpoint.trim() : '';
  const tokenEnv =
    typeof ctx.options.tokenEnv === 'string' && ctx.options.tokenEnv.trim()
      ? ctx.options.tokenEnv.trim()
      : 'COMPANY_TOKEN_PLAN_KEY';
  const planName =
    typeof ctx.options.planName === 'string' && ctx.options.planName.trim()
      ? ctx.options.planName.trim()
      : '内部 Coding Plan';

  if (endpoint) {
    const token = process.env[tokenEnv];
    const headers: Record<string, string> = { Accept: 'application/json' };
    if (token) headers.Authorization = `Bearer ${token}`;

    const response = await fetch(endpoint, { headers });
    if (!response.ok) {
      throw new Error(`内部额度接口返回 HTTP ${response.status}`);
    }
    const data = (await response.json()) as {
      weeklyUsedPercent?: number;
      weeklyResetAt?: string | number;
      fiveHourUsedPercent?: number;
      fiveHourResetAt?: string | number;
      remainingTokensM?: number;
      unlimited?: boolean;
    };

    const nowMs = Date.now();
    const defaultWeeklyReset = new Date(nowMs + 4 * 24 * 3600 * 1000).toISOString();
    const defaultFiveHourReset = new Date(nowMs + 3 * 3600 * 1000).toISOString();

    const windows = [];
    if (typeof data.weeklyUsedPercent === 'number') {
      windows.push({
        id: 'weekly',
        label: '周额度',
        usedPercent: data.weeklyUsedPercent,
        windowDurationMins: 10080,
        resetsAt: data.weeklyResetAt ?? defaultWeeklyReset,
        isPrimary: true,
      });
    }
    if (typeof data.fiveHourUsedPercent === 'number') {
      windows.push({
        id: '5h',
        label: '5h',
        usedPercent: data.fiveHourUsedPercent,
        windowDurationMins: 300,
        resetsAt: data.fiveHourResetAt ?? defaultFiveHourReset,
        isPrimary: windows.length === 0,
      });
    }

    return {
      name: planName,
      status: '公司内部接口实时读取',
      tracks: [
        {
          id: 'default',
          name: planName,
          windows,
          balance:
            typeof data.remainingTokensM === 'number' || data.unlimited
              ? {
                  label: 'Token 余额',
                  amount: data.remainingTokensM ?? null,
                  unit: 'M',
                  unlimited: Boolean(data.unlimited),
                }
              : undefined,
        },
      ],
    };
  }

  // 未配置 endpoint 时返回演练示例数据，方便用 `ht plugin test company-token-plan` 立即验证链路
  const nowMs = Date.now();
  return {
    name: planName,
    status: '示例数据（配置 endpoint 选项后切换为实时接口）',
    tracks: [
      {
        id: 'default',
        name: planName,
        subtitle: '内部配额示例',
        windows: [
          {
            id: 'weekly',
            label: '周额度',
            usedPercent: 32.5,
            windowDurationMins: 10080,
            resetsAt: new Date(nowMs + 3.5 * 24 * 3600 * 1000).toISOString(),
            isPrimary: true,
          },
          {
            id: '5h',
            label: '5h',
            usedPercent: 18,
            windowDurationMins: 300,
            resetsAt: new Date(nowMs + 2.5 * 3600 * 1000).toISOString(),
          },
        ],
        balance: {
          label: 'Token 余额',
          amount: 128,
          unit: 'M',
          unlimited: false,
        },
      },
    ],
  };
}

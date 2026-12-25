# 公司私有 Token Plan 插件示例

这个示例演示如何在**不修改换台任何 Swift 源码**的前提下，把公司内部私有的 Token Plan / 模型配额接入换台的菜单栏圆环、浮窗额度页签、`ht usage`、本机 Web 详情与飞书看板。

## 快速体验

```bash
# 1. 安装本地示例插件
ht plugin add ./examples/plugins/private-token-plan

# 2. 立即试运行，检查返回的额度轨道与窗口
ht plugin test company-token-plan

# 3. 刷新额度并查看（App、Web、飞书看板自动生效）
ht usage refresh
ht usage
```

## 接入真实公司内部接口

通过 `ht plugin options` 配置你的内部网关地址和令牌环境变量名（或在 App「设置 → 插件管理 → 配置项」填写）：

```bash
export COMPANY_TOKEN_PLAN_KEY="your-internal-token"
ht plugin options company-token-plan '{"endpoint":"https://llm-gateway.internal.company.com/api/v1/quota","planName":"公司 Coding Plan"}'
ht plugin test company-token-plan
```

如果公司接口字段不同，直接复制本目录并修改 `index.ts` 中的 `fetchQuota(ctx)` 解析逻辑，再用 `ht plugin add /path/to/your-plugin` 安装即可。

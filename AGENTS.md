# AGENTS.md — Huantai（换台）Agent 工作指南

本文件为操作或扩展 **换台（Huantai）** 仓库的 AI Coding Agent 提供最高密度的架构约束、任务路由与验证闭环。

> **如果你是受用户委托编写外部插件（例如公司私有 Token Plan 或内部 IDE 会话来源），直接阅读 [docs/public/agent-guide.md](docs/public/agent-guide.md)，不要修改任何 Swift 源码。**

---

## 1. 任务路由

| 用户诉求 | 推荐路径 | 必读文件 |
| --- | --- | --- |
| 接入公司私有 Token Plan / 模型配额 | 编写外部 JS/TS 插件，用 `ht plugin add` 安装（**无需改本仓库代码**） | [docs/public/agent-guide.md](docs/public/agent-guide.md)、[examples/plugins/private-token-plan/index.ts](examples/plugins/private-token-plan/index.ts) |
| 接入自定义内部 Agent / IDE 会话来源 | 编写外部 JS/TS `sessionSource` 插件 | [docs/public/agent-guide.md](docs/public/agent-guide.md)、[Sources/HuantaiCore/Plugins/ExternalPluginHost.swift](Sources/HuantaiCore/Plugins/ExternalPluginHost.swift) |
| 开关/排查/配置内置与外部插件 | 使用 `ht plugin` CLI 操作 `plugins.json` | [docs/public/plugins.md](docs/public/plugins.md)、[Sources/ht/PluginCLI.swift](Sources/ht/PluginCLI.swift) |
| 修改换台核心引擎或插件协议 | 修改 `Sources/HuantaiCore/`（**严守零外部依赖红线**） | [Package.swift](Package.swift)、[Sources/HuantaiCore/Plugins/PluginProtocols.swift](Sources/HuantaiCore/Plugins/PluginProtocols.swift) |
| 修改现有集成（Codex/AGY/Botmux/DSH/Orca/Alma） | 修改 `Sources/HuantaiBuiltinPlugins/` | [Sources/HuantaiBuiltinPlugins/BuiltinPlugins.swift](Sources/HuantaiBuiltinPlugins/BuiltinPlugins.swift) |
| 修改原生 App UI / Web / 飞书卡片 | 分别修改 `Sources/HuantaiApp/`、`Sources/HuantaiWeb/`、`Sources/HuantaiFeishu/` | [docs/public/development.md](docs/public/development.md) |

---

## 2. 架构边界与硬约束（禁止违反）

### 模块依赖拓扑

```text
HuantaiCore (dependencies: [])                 ← 零第三方库、零 SQLite、零外部产品名
  ▲
  ├── HuantaiBuiltinPlugins (+ CSQLite)        ← 11 个默认内置插件（Codex/AGY/Botmux/DSH/Orca/Alma 等）
  ├── HuantaiWeb                               ← 本机只读 Web（通用遍历 usage.providers）
  ├── HuantaiFeishu                            ← 飞书长连接与看板卡片（通用遍历 usage.providers）
  ├── ht (+ BuiltinPlugins, Feishu)            ← CLI（含 ht plugin）
  └── HuantaiApp (+ BuiltinPlugins, Web, Feishu) ← macOS SwiftUI + AppKit 菜单栏应用
```

### 硬约束清单
1. **`HuantaiCore` 绝对纯净**：
   - `Package.swift` 中 `HuantaiCore` 必须保持 `dependencies: []`。
   - `Sources/HuantaiCore/` 中禁止出现任何外部产品名、专有协议、硬编码目录或 SQLite 调用。修改核心代码后必须通过以下零匹配审计：
     ```bash
     grep -rn -i "codex\|agy\|botmux\|dsh\|deepseek\|orca\|alma\|feishu\|lark\|sqlite\|claude\|gemini" Sources/HuantaiCore/
     # 预期：无任何输出（exit code 1）
     ```
2. **统一配置入口**：所有内置/外部插件的开关、预设（`all` / `essentials`）、目录覆盖（`options.home`）、远端目标（`codex-remote` 的 `options.targets`）统一保存在 `<HUANTAI_HOME>/plugins.json`，不要重新引入旧版 `config.json` 或 `StoreConfiguration`。
3. **安全与隐私边界**：
   - 严禁把 API Key / Bearer Token / Cookie 明文写入 `plugins.json` 或日志；外部插件应通过 `tokenEnv` 配置项在运行时读取 `process.env[...]`。
   - 不持久化用户完整对话正文；回复预览截断在 320 字符内。
   - 外部插件的 `openURL` 必须在 `manifest.openSchemes` 显式声明协议，且禁止 `javascript:`/`data:`/`file:`/`vbscript:`/`blob:` 及含凭据/控制字符的 URL。
4. **工作区范围**：`pets/` 是独立的硬件宠物子项目，非明确要求不要改动。

---

## 3. 确定性构建与验证命令

不要裸跑 `swift test`（会触发不必要的 keychain/netrc 或缓存路径差异），始终使用仓库脚本：

```bash
# 1. 全量单元测试（覆盖 Core / BuiltinPlugins / Web / Feishu / App）
./scripts/test.sh

# 2. 构建并签名本地 App（build/换台.app）与 CLI（bin/ht）
./scripts/build.sh

# 3. 隔离环境验证 ht plugin 全链路（不污染用户真实数据）
TMP_HOME=$(mktemp -d /tmp/huantai-agent-verify-XXXXXX)
HUANTAI_HOME="$TMP_HOME" ./bin/ht plugin builtin
HUANTAI_HOME="$TMP_HOME" ./bin/ht plugin add ./examples/plugins/private-token-plan
HUANTAI_HOME="$TMP_HOME" ./bin/ht plugin test company-token-plan --json
rm -rf "$TMP_HOME"

# 4. 代码格式与脚本检查
xcrun swift-format lint --strict --recursive Package.swift Sources Tests
bash -n scripts/*.sh bin/ht
```

---

## 4. 关键状态目录与环境变量

- **生产默认目录**：`~/Library/Application Support/huantai`
- **仓库开发脚本默认目录**：`.local/state/`（`./bin/ht` 与 `./scripts/run-demo.sh` 共享）
- **常用覆盖变量**：
  - `HUANTAI_HOME`：覆盖状态目录（`plugins.json`、`plugins/`、`index.json`、`usage.json`）
  - `HUANTAI_PLUGIN_RUNTIME`：显式指定 `bun` 或 `node` 路径
  - `HUANTAI_TEST_MODE=1`：禁用真实账户刷新与登录目录持久化，隔离测试环境

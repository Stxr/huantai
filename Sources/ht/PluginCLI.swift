import Foundation
import HuantaiBuiltinPlugins
import HuantaiCore

let pluginHelp = """
    用法: ht plugin [list] [--json]
          ht plugin add <路径 | github:owner/repo | git URL | npm:包名>   安装外部 JS/TS 插件
          ht plugin rm <插件 ID>                                          移除外部插件
          ht plugin on|off <插件 ID>                                      启用或关闭插件（内置或外部）
          ht plugin options <插件 ID> [<JSON 对象> | clear]               查看或设置插件配置项
          ht plugin test <插件 ID> [--json]                               试运行插件并检查返回结构
          ht plugin builtin [on|off <插件 ID>] [--json]                   列出或开关内置插件
          ht plugin preset essentials|all                                 切换内置插件预设
          ht plugin dump [--json]                                         展示全部插件配置与生效来源
    """

func runPluginCLI(_ rawArgs: [String]) throws {
    var args = rawArgs
    let json = args.contains("--json")
    args.removeAll { $0 == "--json" }

    if args.first == "help" || args.first == "--help" || args.first == "-h" {
        print(pluginHelp)
        return
    }

    let store = SessionStore()
    let subcommand = args.isEmpty ? "list" : args.removeFirst()

    switch subcommand {
    case "list":
        guard args.isEmpty else { throw HuantaiError.invalidConfiguration("用法：ht plugin [list] [--json]") }
        let config = try store.pluginConfig()
        if json {
            try writeJSON(config.external)
        } else if config.external.isEmpty {
            print("暂无外部插件。添加方式：ht plugin add <本地路径 | github:owner/repo | npm:包名>")
        } else {
            for plugin in config.external {
                let dot = plugin.enabled ? "●" : "○"
                let state = plugin.enabled ? "on " : "off"
                let caps = plugin.capabilities.map(\.rawValue).joined(separator: ",")
                print(
                    "\(dot) \(plugin.id.padding(toLength: 20, withPad: " ", startingAt: 0)) \(state)  [\(caps)]  \(plugin.name) (\(plugin.version))"
                )
            }
        }

    case "add":
        guard args.count == 1 else {
            throw HuantaiError.invalidConfiguration("用法：ht plugin add <本地文件|目录|github:owner/repo|npm:包名>")
        }
        let record = try store.installExternalPlugin(specifier: args[0])
        if json {
            try writeJSON(record)
        } else {
            let caps = record.capabilities.map(\.rawValue).joined(separator: ", ")
            print("已安装插件 \(record.id)（\(record.name) v\(record.version)）")
            print("能力：\(caps)")
            print("入口：\(record.resolvedEntryURL.path)")
            if !record.optionsSchema.isEmpty {
                let keys = record.optionsSchema.map(\.key).joined(separator: ", ")
                print("可配置项：\(keys)（使用 ht plugin options \(record.id) '{...}' 设置）")
            }
            print("验证方式：ht plugin test \(record.id)")
        }

    case "rm", "remove":
        guard args.count == 1 else { throw HuantaiError.invalidConfiguration("用法：ht plugin rm <插件 ID>") }
        try store.removeExternalPlugin(id: args[0])
        print("已移除插件 \(args[0])")

    case "on", "off":
        guard args.count == 1 else {
            throw HuantaiError.invalidConfiguration("用法：ht plugin \(subcommand) <插件 ID>")
        }
        let enabled = subcommand == "on"
        _ = try store.setPluginEnabled(id: args[0], enabled: enabled)
        print("\(enabled ? "已启用" : "已关闭")插件 \(args[0])")

    case "options":
        guard args.count == 1 || args.count == 2 else {
            throw HuantaiError.invalidConfiguration("用法：ht plugin options <插件 ID> [<JSON 对象> | clear]")
        }
        let id = args[0]
        if args.count == 1 {
            let report = try store.pluginDump()
            guard let item = report.plugins.first(where: { $0.id == id }) else {
                throw PluginError.pluginNotFound(id)
            }
            try writeJSON(item.options)
        } else if args[1] == "clear" || args[1] == "off" {
            _ = try store.setPluginOptions(id: id, options: nil)
            print("已清空插件 \(id) 的配置项。")
        } else {
            guard let data = args[1].data(using: .utf8),
                let parsed = try? JSONDecoder().decode([String: JSONValue].self, from: data)
            else {
                throw HuantaiError.invalidConfiguration(
                    "配置项必须为合法 JSON 对象，例如 '{\"endpoint\":\"https://...\"}'。")
            }
            _ = try store.setPluginOptions(id: id, options: parsed)
            print("已更新插件 \(id) 的配置项。")
        }

    case "test":
        guard args.count == 1 else {
            throw HuantaiError.invalidConfiguration("用法：ht plugin test <插件 ID> [--json]")
        }
        let result = try store.testPlugin(id: args[0])
        if json {
            try writeJSON(result)
        } else {
            print(
                "插件 \(result.pluginID)（\(result.name)，\(result.origin.title)）测试通过 · \(String(format: "%.1f", result.durationMilliseconds)) ms"
            )
            if let quota = result.quota {
                print("额度状态：\(quota.status)")
                for track in quota.tracks {
                    var parts: [String] = []
                    for window in track.windows {
                        parts.append("\(window.label) 剩余 \(String(format: "%.1f", window.remainingPercent))%")
                    }
                    if let balance = track.balance {
                        parts.append("\(balance.label) \(balance.displayValue)")
                    }
                    print("  · \(track.name)：\(parts.isEmpty ? "无窗口" : parts.joined(separator: "；"))")
                }
            }
            if let count = result.sessionCount {
                print("会话扫描：\(count) 个会话（\(result.sourceStatus ?? "已连接")）")
            }
        }

    case "builtin":
        if args.isEmpty {
            let report = try store.pluginDump()
            let builtins = report.plugins.filter { $0.origin == .builtin }
            if json {
                try writeJSON(builtins)
            } else {
                for item in builtins {
                    let dot = item.enabled ? "●" : "○"
                    let state = item.enabled ? "on " : "off"
                    let caps = item.capabilities.map(\.rawValue).joined(separator: ",")
                    print(
                        "\(dot) \(item.id.padding(toLength: 18, withPad: " ", startingAt: 0)) \(state)  [\(caps)]  \(item.name)"
                    )
                }
                print("配置文件：\(report.file)（预设：\(report.preset.rawValue)）")
            }
        } else if args.count == 2, ["on", "off"].contains(args[0]) {
            let enabled = args[0] == "on"
            let id = args[1]
            guard store.pluginRegistry.builtin(id: id) != nil else {
                throw PluginError.pluginNotFound(id)
            }
            _ = try store.setPluginEnabled(id: id, enabled: enabled)
            print("\(enabled ? "已启用" : "已关闭")内置插件 \(id)")
        } else {
            throw HuantaiError.invalidConfiguration("用法：ht plugin builtin [on|off <插件 ID>] [--json]")
        }

    case "preset":
        guard args.count == 1, let preset = PluginPreset(rawValue: args[0]) else {
            throw HuantaiError.invalidConfiguration("用法：ht plugin preset essentials|all")
        }
        _ = try store.setPluginPreset(preset)
        print("已将内置插件预设切换为 \(preset.title)。")

    case "dump":
        guard args.isEmpty else { throw HuantaiError.invalidConfiguration("用法：ht plugin dump [--json]") }
        let report = try store.pluginDump()
        if json {
            try writeJSON(report)
        } else {
            print("file: \(report.file)")
            print("exists: \(report.exists)")
            print("api: \"\(report.api)\"")
            print("preset: \(report.preset.rawValue)")
            print("runtime: \(report.runtime ?? "未检测到 bun/node")")
            print("plugins:")
            for item in report.plugins {
                let caps = item.capabilities.map(\.rawValue).joined(separator: ", ")
                print("  - id: \(item.id) (\(item.origin.rawValue))")
                print("    name: \(item.name)")
                print("    capabilities: [\(caps)]")
                print("    enabled: \(item.enabled) (source: \(item.enabledSource), state: \(item.state))")
                if let source = item.source {
                    print("    source: \(source)")
                }
                if !item.options.isEmpty {
                    let keys = item.options.keys.sorted().joined(separator: ", ")
                    print("    options: {\(keys)}")
                }
            }
        }

    default:
        throw HuantaiError.invalidConfiguration("未知插件命令「\(subcommand)」。使用 ht plugin help 查看用法。")
    }
}

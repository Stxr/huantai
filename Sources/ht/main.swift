import AppKit
import Darwin
import Foundation
import HuantaiBuiltinPlugins
import HuantaiCore

signal(SIGPIPE, SIG_IGN)
BuiltinPlugins.installAsDefault()

let help = """
    换台 ht — 本地只读会话索引与插件化额度管理

      ht list [--favorites] [--completed|--include-completed] [--json] [--cached]
      ht query <标题或目录关键词> [--favorites] [--completed|--include-completed] [--json] [--cached]
      ht refresh [--json]
      ht benchmark [次数，默认10] [--json]
      ht open <会话 ID 或唯一前缀> [--dry-run]
      ht favorite <ID> [on|off|toggle]
      ht complete <ID>
      ht reopen <ID>
      ht usage [--json]
      ht usage refresh [--json]
      ht usage import <官方 JSON 快照文件>
      ht plugin [list|add|rm|on|off|options|test|builtin|preset|dump]
      ht config
      ht config map <ID> <已支持的来源链接>
      ht config remote-add <名称> <user@host> [会话根目录] [Botmux 数据目录]
      ht config remote-remove <名称>
      ht config remote-sync
      ht hook alma
      ht bot help

    收藏、完成状态、索引与插件配置保存在 HUANTAI_HOME 或 ~/Library/Application Support/huantai。
    默认只展示未完成会话；--completed 查看已完成，--include-completed 查看全部。
    所有外部来源与额度（含公司私有 Token Plan）均通过插件系统管理。
    """

func writeJSON<T: Encodable>(_ value: T) throws {
    let encoder = HuantaiJSON.encoder()
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

private func printBalance(provider: QuotaProviderSnapshot, track: QuotaTrack) {
    guard let balance = track.balance else { return }
    let base = "\(balance.label) \(balance.displayValue)"
    let preferences =
        Bundle.main.bundleIdentifier == "local.huantai.app"
        ? UserDefaults.standard : UserDefaults(suiteName: "local.huantai.app")
    guard ProcessInfo.processInfo.environment["HUANTAI_HOME"] == nil, let preferences,
        let budget = provider.balanceBudget(
            trackID: track.id, through: QuotaBalanceBudget.lastDay(in: preferences))
    else {
        print("  " + base)
        return
    }
    print("  " + base + " · " + budget.displayText)
}

func chooseSession(_ id: String, from snapshot: IndexSnapshot) throws -> SessionRecord {
    if let exact = snapshot.sessions.first(where: { $0.id == id }) { return exact }
    let matches = snapshot.sessions.filter { $0.id.hasPrefix(id) }
    guard matches.count == 1, let match = matches.first else {
        throw HuantaiError.invalidConfiguration(matches.isEmpty ? "未找到会话 ID。" : "ID 前缀不唯一，请使用更长 ID。")
    }
    return match
}

func printSessions(_ sessions: [SessionRecord]) {
    if sessions.isEmpty {
        print("没有匹配会话。")
        return
    }
    let formatter = ISO8601DateFormatter()
    for session in sessions {
        let date = session.lastAIReplyAt.map(formatter.string(from:)) ?? "暂无 AI 回复"
        print("\(session.isFavorite ? "★" : "☆") \(session.id)  \(date)")
        print("  \(session.title)")
        print(
            "  \(session.isCompleted ? "已完成" : "未完成") · \(session.source) · \(session.machine) · \(session.cwd)"
        )
    }
}

func run() throws {
    var args = Array(CommandLine.arguments.dropFirst())
    guard !args.isEmpty, args[0] != "help", args[0] != "--help", args[0] != "-h" else {
        print(help)
        return
    }
    let command = args.removeFirst()
    if command == "hook", args == ["alma"] {
        if let data = try? FileHandle.standardInput.readToEnd() {
            try? SessionStore().receiveAlmaHook(data)
        }
        return
    }
    if command == "bot" {
        try runFeishuBotCLI(args)
        return
    }
    if command == "plugin" {
        try runPluginCLI(args)
        return
    }
    let json = args.contains("--json")
    let favoritesOnly = args.contains("--favorites")
    let cached = args.contains("--cached")
    let completedOnly = args.contains("--completed")
    let includeCompleted = args.contains("--include-completed")
    let flags = args.filter { $0.hasPrefix("--") }
    let allowedFlags: Set<String> =
        command == "open"
        ? ["--dry-run"]
        : (command == "list" || command == "query"
            ? ["--json", "--favorites", "--cached", "--completed", "--include-completed"] : ["--json"])
    guard flags.allSatisfy({ allowedFlags.contains($0) }) else {
        throw HuantaiError.invalidConfiguration("未知参数。使用 ht --help 查看命令。")
    }
    args.removeAll { $0.hasPrefix("--") }
    guard !completedOnly || !includeCompleted else {
        throw HuantaiError.invalidConfiguration("--completed 与 --include-completed 请选择其中一个。")
    }
    let store = SessionStore()
    switch command {
    case "benchmark":
        let count = args.first.flatMap(Int.init) ?? 10
        guard args.count <= 1, args.isEmpty || Int(args[0]) != nil, (2...50).contains(count) else {
            throw HuantaiError.invalidConfiguration("用法：ht benchmark [2到50次] [--json]")
        }
        struct Sample: Encodable {
            var durationMilliseconds: Double
            var sessionCount: Int
            var scan: ScanDiagnostics?
        }
        struct Report: Encodable {
            var samples: [Sample]
            var warmMedianMilliseconds: Double
            var warmP95Milliseconds: Double
        }
        var samples: [Sample] = []
        for _ in 0..<count {
            let start = ProcessInfo.processInfo.systemUptime
            let value = try store.refresh()
            samples.append(
                Sample(
                    durationMilliseconds: (ProcessInfo.processInfo.systemUptime - start) * 1000,
                    sessionCount: value.sessions.count, scan: value.scan))
        }
        let warm = samples.dropFirst().map(\.durationMilliseconds).sorted()
        let report = Report(
            samples: samples, warmMedianMilliseconds: warm[warm.count / 2],
            warmP95Milliseconds: warm[min(warm.count - 1, Int(ceil(Double(warm.count) * 0.95)) - 1)])
        if json {
            try writeJSON(report)
        } else {
            print(
                String(
                    format: "首次 %.1f ms；后续中位数 %.1f ms，P95 %.1f ms；%d 个会话。",
                    samples[0].durationMilliseconds, report.warmMedianMilliseconds,
                    report.warmP95Milliseconds, samples[0].sessionCount))
        }
    case "list", "query":
        guard command != "query" || !args.isEmpty else {
            throw HuantaiError.invalidConfiguration("用法：ht query <关键词>")
        }
        guard command != "list" || args.isEmpty else {
            throw HuantaiError.invalidConfiguration("用法：ht list [--favorites] [--json]")
        }
        let snapshot = try cached ? store.snapshot() : store.refresh()
        let sessions = snapshot.filteredSessions(
            query: args.joined(separator: " "), favoritesOnly: favoritesOnly,
            includeCompleted: completedOnly || includeCompleted
        )
        .filter { !completedOnly || $0.isCompleted }
        if json {
            try writeJSON(sessions)
        } else {
            printSessions(sessions)
            if snapshot.sessions.isEmpty {
                for source in snapshot.sources { print("\(source.name)：\(source.status)") }
            }
        }
    case "refresh":
        guard args.isEmpty else { throw HuantaiError.invalidConfiguration("用法：ht refresh [--json]") }
        let snapshot = try store.refresh(waitForRemote: true)
        if json {
            try writeJSON(snapshot)
        } else {
            print("已刷新 \(snapshot.sessions.count) 个会话，按 AI 最后回复倒序。")
            for source in snapshot.sources { print("\(source.name)：\(source.status)") }
        }
    case "complete", "reopen":
        guard args.count == 1 else { throw HuantaiError.invalidConfiguration("用法：ht \(command) <ID>") }
        let session = try chooseSession(args[0], from: store.snapshot())
        try store.setCompleted(id: session.id, value: command == "complete")
        print("\(command == "complete" ? "已完成" : "已恢复为未完成") \(session.id)")
    case "favorite":
        guard args.count == 1 || args.count == 2 else {
            throw HuantaiError.invalidConfiguration("用法：ht favorite <ID> [on|off|toggle]")
        }
        let session = try chooseSession(args[0], from: store.snapshot())
        let action = args.count == 2 ? args[1] : "toggle"
        guard ["on", "off", "toggle"].contains(action) else {
            throw HuantaiError.invalidConfiguration("收藏动作需为 on、off 或 toggle。")
        }
        let favorite = action == "toggle" ? !session.isFavorite : action == "on"
        try store.setFavorite(id: session.id, value: favorite)
        print("\(favorite ? "已收藏" : "已取消收藏") \(session.id)")
    case "open":
        guard args.count == 1 else { throw HuantaiError.invalidConfiguration("用法：ht open <ID> [--dry-run]") }
        let session = try chooseSession(args[0], from: store.snapshot())
        guard let link = session.openURL, let validated = store.validatedOpenURL(link),
            let url = URL(string: validated)
        else {
            throw HuantaiError.invalidConfiguration(
                session.openUnavailableReason ?? "该会话尚无已支持的来源链接。可用 ht config map 配置。")
        }
        if flags.contains("--dry-run") {
            print(validated)
            return
        }
        final class OpenResultBox: @unchecked Sendable {
            var finished = false
            var error: Error?
        }
        let box = OpenResultBox()
        store.openSessionURL(url) { error in
            box.error = error
            box.finished = true
        }
        let deadline = Date().addingTimeInterval(16)
        while !box.finished, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard box.finished else { throw HuantaiError.sourceUnavailable("来源应用打开超时。") }
        if let openingError = box.error { throw openingError }
        print("已请求打开 \(session.id)")
    case "usage":
        if args.first == "refresh" {
            guard args.count == 1 else {
                throw HuantaiError.invalidConfiguration("用法：ht usage refresh [--json]")
            }
            let usage = try store.refreshUsage()
            if json {
                try writeJSON(usage)
            } else if usage.providers.isEmpty {
                print("没有启用的额度插件。")
            } else {
                for provider in usage.providers {
                    print("\(provider.name)（\(provider.pluginID)）：\(provider.status)")
                    for track in provider.tracks {
                        printBalance(provider: provider, track: track)
                    }
                }
            }
        } else if args.first == "import" {
            guard args.count == 2 else {
                throw HuantaiError.invalidConfiguration("用法：ht usage import <官方 JSON 快照文件>")
            }
            let summary = try store.importUsageSnapshot(
                from: URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath))
            if json { try writeJSON(summary) } else { print("已导入离线快照；非实时账户连接。") }
        } else {
            guard args.isEmpty else { throw HuantaiError.invalidConfiguration("用法：ht usage [--json]") }
            let usage = store.cachedUsage()
            if json {
                try writeJSON(usage)
            } else if usage.providers.isEmpty {
                print("暂无额度数据，请运行 ht usage refresh。")
            } else {
                for provider in usage.providers {
                    print("\(provider.name)（\(provider.pluginID)）：\(provider.status)")
                    for track in provider.tracks {
                        var parts: [String] = []
                        if let primary = track.primaryWindow {
                            let projection = UsageProjection.calculate(window: primary.usageWindow)
                            var text =
                                "\(primary.label)剩余 \(String(format: "%.1f", primary.remainingPercent))%（\(UsageDate.resetText(resetsAt: primary.resetsAt))）"
                            if let today = projection.todayReferenceRemainingPercent {
                                let label = today < 0 ? "今日超出" : "今日参考剩余"
                                text += "，\(label) \(String(format: "%.1f", abs(today)))%"
                            }
                            parts.append(text)
                        }
                        for win in track.secondaryWindows {
                            parts.append(
                                "\(win.label) 剩余 \(String(format: "%.1f", win.remainingPercent))%（\(UsageDate.shortResetTimeText(resetsAt: win.resetsAt))）"
                            )
                        }
                        print("  \(track.name)：\(parts.isEmpty ? "暂无窗口数据" : parts.joined(separator: "；"))")
                        printBalance(provider: provider, track: track)
                        if let count = track.resetCount {
                            print("  重置卡 \(count) 张")
                            if count > 0 {
                                let credits = Array((track.resetCredits ?? []).prefix(count))
                                for (index, credit) in credits.enumerated() {
                                    print("    第\(index + 1)张 · \(UsageDate.creditExpiryText(credit))")
                                }
                                if credits.count < count {
                                    print("    另有 \(count - credits.count) 张，明细暂未返回")
                                }
                            }
                        }
                    }
                }
            }
        }
    case "config":
        if args.isEmpty {
            if json {
                try writeJSON(store.pluginDump())
            } else {
                print("数据目录：\(store.dataDirectory.path)")
                print("插件配置：\(store.pluginConfigStore.fileURL.path)")
                let targets = CodexRemoteSessionPlugin.targets(in: store)
                if targets.isEmpty { print("远端目标未配置。") }
                for target in targets { print("\(target.name)：\(target.host) · \(target.sessionRoot)") }
            }
        } else if args.first == "map" {
            guard args.count == 3 else {
                throw HuantaiError.invalidConfiguration("用法：ht config map <ID> <已核验 URL>")
            }
            let session = try chooseSession(args[1], from: store.snapshot())
            try store.setOpenMapping(id: session.id, url: args[2])
            print("已保存打开映射 \(session.id)")
        } else if args.first == "remote-sync", args.count == 1 {
            let snapshot = try store.refresh(waitForRemote: true)
            if json {
                try writeJSON(snapshot)
            } else {
                for source in snapshot.sources { print("\(source.name)：\(source.status)") }
            }
        } else if args.first == "remote-remove", args.count == 2 {
            let targets = CodexRemoteSessionPlugin.targets(in: store).filter {
                $0.name == args[1] || $0.id == args[1]
            }
            guard targets.count == 1, let target = targets.first else {
                throw HuantaiError.invalidConfiguration("远端名称不唯一或不存在，请指定配置 ID。")
            }
            try CodexRemoteSessionPlugin.removeTarget(id: target.id, in: store)
            print("已移除远端目标。")
        } else if args.first == "remote-add" {
            guard (3...5).contains(args.count) else {
                throw HuantaiError.invalidConfiguration(
                    "用法：ht config remote-add <名称> <user@host> [根目录] [Botmux 数据目录]")
            }
            let target = RemoteTarget(
                id: "ssh-" + args[1], name: args[1], host: args[2],
                sessionRoot: args.count >= 4 ? args[3] : "~/.codex",
                botmuxRoot: args.count == 5 ? args[4] : nil)
            try CodexRemoteSessionPlugin.saveTarget(target, in: store)
            print("已保存远端目标；App 将后台同步，可运行 ht config remote-sync 立即同步。")
        } else {
            throw HuantaiError.invalidConfiguration("未知配置命令。使用 ht --help 查看命令。")
        }
    default: throw HuantaiError.invalidConfiguration("未知命令。使用 ht --help 查看命令。")
    }
}

do { try run() } catch {
    let message = "ht：\(error.localizedDescription)\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}

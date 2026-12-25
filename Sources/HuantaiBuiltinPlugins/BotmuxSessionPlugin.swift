import AppKit
import CSQLite
import Foundation
import HuantaiCore

/// Built-in enricher plugin associating local Codex sessions with Botmux Feishu chats & threads.
public final class BotmuxSessionPlugin: SessionEnricherPlugin, @unchecked Sendable {
    public let manifest = PluginManifest(
        id: BuiltinPluginID.botmux,
        name: "Botmux",
        version: "1.0.0",
        description: "关联本机 Botmux 数据库，将对应 Codex 会话映射为飞书会话/话题跳转链接",
        origin: .builtin,
        capabilities: [.sessionEnricher],
        openSchemes: ["lark", "https", "x-feishu"],
        defaultEnabledInEssentials: true,
        defaultEnabledInAll: true,
        symbol: "bubble.left.and.bubble.right")

    public let enrichOrder = 10
    public let defaultDirectory: URL?
    private let fileManager = FileManager.default

    public init(defaultDirectory: URL? = nil) {
        self.defaultDirectory = defaultDirectory
    }

    public static func defaultRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL
    {
        if let env = environment["HUANTAI_BOTMUX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !env.isEmpty
        {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".botmux/data/session-stores", isDirectory: true)
    }

    public func enrich(
        sessions: inout [SessionRecord],
        sources: inout [SourceStatus],
        openMappings: [String: String],
        context: PluginContext,
        validateURL: (String) -> String?
    ) throws {
        let botmuxDir =
            context.optionPath() ?? defaultDirectory ?? Self.defaultRoot(environment: context.environment)
        let topics = BotmuxTopics(directory: context.dataDirectory)
        let botmux = readBotmuxAssociations(in: botmuxDir, topics: topics)
        guard botmux.databaseCount > 0 else { return }

        for index in sessions.indices where botmux.sessionIDs.contains(sessions[index].id) {
            sessions[index].source = "Botmux"
            if let title = botmux.titles[sessions[index].id] {
                sessions[index].title = title
            }
            sessions[index].openURL =
                openMappings[sessions[index].id].flatMap(validateURL)
                ?? botmux.openURLs[sessions[index].id]
            if sessions[index].openURL == nil {
                sessions[index].openUnavailableReason =
                    botmux.unavailableReasons[sessions[index].id]
                    ?? "Botmux 会话尚无已核验的飞书链接，可显式配置映射"
            } else {
                sessions[index].openUnavailableReason = nil
            }
        }
        sources.append(
            SourceStatus(
                id: "botmux",
                name: "本机 Botmux",
                status: "已关联 \(sessions.filter { $0.source == "Botmux" }.count) 个 Codex 会话（只读）"))
    }

    public func validateOpenURL(_ urlString: String, context: PluginContext?) -> String? {
        guard urlString.count <= 4096,
            !urlString.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            let components = URLComponents(string: urlString), components.user == nil,
            components.password == nil, components.port == nil,
            let scheme = components.scheme?.lowercased(),
            ["https", "lark", "x-feishu"].contains(scheme),
            components.host?.lowercased() == "applink.feishu.cn",
            components.fragment == nil, let items = components.queryItems
        else { return nil }
        if components.path == "/client/chat/open",
            items.count == 1, items[0].name == "openChatId"
        {
            return SourceOpening.feishuChatURL(chatID: items[0].value ?? "")
        }
        let names: Set<String> = [
            "open_chat_id", "open_thread_id", "openchatid", "openthreadid", "thread_position",
        ]
        guard components.path == "/client/thread/open", items.count == names.count,
            Set(items.map(\.name)) == names
        else { return nil }
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        guard values["open_chat_id"] == values["openchatid"],
            values["open_thread_id"] == values["openthreadid"], values["thread_position"] == "-1"
        else { return nil }
        return SourceOpening.feishuThreadURL(
            chatID: values["open_chat_id"] ?? "", threadID: values["open_thread_id"] ?? "")
    }

    public func openSessionURL(
        _ url: URL,
        context: PluginContext?,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        guard let application = SourceOpening.feishuApplication() else {
            completion(HuantaiError.sourceUnavailable("未找到支持原生链接的飞书客户端，请先安装飞书。"))
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init()) {
            _, error in completion(error)
        }
    }

    private func readBotmuxAssociations(in botmuxDirectory: URL, topics: BotmuxTopics) -> (
        sessionIDs: Set<String>, titles: [String: String], openURLs: [String: String],
        unavailableReasons: [String: String], databaseCount: Int
    ) {
        let root = botmuxDirectory.resolvingSymlinksInPath().standardizedFileURL
        guard
            let children = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles])
        else {
            return ([], [:], [:], [:], 0)
        }
        var ids = Set<String>()
        var titles: [String: String] = [:]
        var openURLs: [String: String] = [:]
        var unavailableReasons: [String: String] = [:]
        var count = 0
        for directory in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(32) {
            guard
                let properties = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
                ),
                properties.isDirectory == true, properties.isSymbolicLink != true
            else { continue }
            let url = directory.appendingPathComponent("sessions.db")
            guard url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root.path + "/"),
                fileManager.fileExists(atPath: url.path),
                (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            else { continue }
            var database: OpaquePointer?
            guard
                sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
                    == SQLITE_OK,
                let database
            else {
                if let database { sqlite3_close(database) }
                continue
            }
            defer { sqlite3_close(database) }
            sqlite3_busy_timeout(database, 500)
            var statement: OpaquePointer?
            let query =
                "SELECT json_extract(row, '$.cliSessionId'), json_extract(row, '$.title'), json_extract(row, '$.nativeSessionTitle'), json_extract(row, '$.scope'), json_extract(row, '$.chatId'), json_extract(row, '$.larkThreadId'), json_extract(row, '$.rootMessageId') FROM sessions WHERE json_valid(row)"
            guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK, let statement else {
                continue
            }
            defer { sqlite3_finalize(statement) }
            count += 1
            while sqlite3_step(statement) == SQLITE_ROW {
                if let value = sqlite3_column_text(statement, 0) {
                    let id = String(cString: value)
                    if !id.isEmpty {
                        ids.insert(id)
                        if titles[id] == nil {
                            let title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
                            let nativeTitle =
                                sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
                            titles[id] =
                                BuiltinSessionMetadata.validDisplayTitle(title)
                                ?? BuiltinSessionMetadata.validDisplayTitle(nativeTitle)
                        }
                        let scope = sqlite3_column_text(statement, 3).map { String(cString: $0) } ?? ""
                        let chatID = sqlite3_column_text(statement, 4).map { String(cString: $0) } ?? ""
                        var threadID = sqlite3_column_text(statement, 5).map { String(cString: $0) } ?? ""
                        let rootID = sqlite3_column_text(statement, 6).map { String(cString: $0) } ?? ""
                        if scope == "thread", SourceOpening.feishuChatURL(chatID: chatID) != nil,
                            !BotmuxTopics.validTopic(threadID)
                        {
                            threadID = topics.topic(root: rootID) ?? threadID
                        }
                        if scope == "chat", let link = SourceOpening.feishuChatURL(chatID: chatID) {
                            openURLs[id] = link
                            unavailableReasons.removeValue(forKey: id)
                        } else if scope == "thread",
                            let link = SourceOpening.feishuThreadURL(chatID: chatID, threadID: threadID)
                        {
                            openURLs[id] = link
                            unavailableReasons.removeValue(forKey: id)
                        } else {
                            unavailableReasons[id] =
                                scope == "thread"
                                ? (SourceOpening.feishuChatURL(chatID: chatID) == nil
                                    ? "Botmux 话题缺少有效飞书聊天 ID"
                                    : "Botmux 话题缺少有效的 omt_ 话题 ID；需要补充对应话题链接")
                                : "Botmux 记录没有有效飞书聊天目标（如 headless 会话）"
                        }
                    }
                }
            }
        }
        return (ids, titles, openURLs, unavailableReasons, count)
    }
}

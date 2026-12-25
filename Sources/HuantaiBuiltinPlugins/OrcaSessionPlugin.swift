import AppKit
import Foundation
import HuantaiCore

/// Built-in session source + enricher plugin for Orca workspaces and Orca-hosted Codex sessions.
public final class OrcaSessionPlugin: SessionSourcePlugin, SessionEnricherPlugin, @unchecked Sendable {
    public let manifest = PluginManifest(
        id: BuiltinPluginID.orca,
        name: "Orca",
        version: "1.0.0",
        description: "只读索引本机 Orca 会话与工作区，并将 Orca 托管的 Codex 会话优先路由回 Orca",
        origin: .builtin,
        capabilities: [.sessionSource, .sessionEnricher],
        openSchemes: ["orca"],
        optionsSchema: [
            PluginOptionField(
                key: "home", label: "Orca 数据目录", type: .path,
                description: "默认 ~/Library/Application Support/orca")
        ],
        defaultEnabledInEssentials: true,
        defaultEnabledInAll: true,
        symbol: "macwindow")

    public let reportsDisabledStatus = true
    public let enrichOrder = 20
    public let defaultDirectory: URL?
    private let scanner = OrcaScanner()
    private let lock = NSLock()
    private var lastScanAssociations: [String: OrcaCodexAssociation] = [:]

    public init(defaultDirectory: URL? = nil) {
        self.defaultDirectory = defaultDirectory
    }

    public static func defaultRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL
    {
        if let env = environment["HUANTAI_ORCA_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !env.isEmpty
        {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/orca", isDirectory: true)
    }

    public func scanSessions(
        context: PluginContext,
        previousSessions: [SessionRecord],
        waitForRemote: Bool
    ) throws -> SessionScanResult {
        lock.lock()
        defer { lock.unlock() }
        let root = resolveRoot(context: context)
        var diagnostics = ScanDiagnostics()
        do {
            let result = try scanner.scan(home: root, diagnostics: &diagnostics)
            lastScanAssociations = result.codexAssociations
            let bridgeSuffix = result.bridgeReady ? " · 桥接已就绪" : " · CLI 回退"
            let detail =
                result.unreadable == 0
                ? "已连接（只读）；\(result.sessions.count) 个会话" + bridgeSuffix
                : "已读取 \(result.sessions.count) 个会话；\(result.unreadable) 个记录不可读" + bridgeSuffix
            return SessionScanResult(
                sessions: result.sessions,
                sources: [SourceStatus(id: "orca", name: "本机 Orca", status: detail)],
                metadataFresh: true,
                diagnostics: diagnostics)
        } catch {
            lastScanAssociations = [:]
            let previous = previousSessions.filter { $0.source == "Orca" && $0.id.hasPrefix("orca:") }
            let detail = previous.isEmpty ? "未连接：Orca 会话库不存在或不可读" : "Orca 会话库暂不可读；显示上次缓存"
            return SessionScanResult(
                sessions: previous,
                sources: [SourceStatus(id: "orca", name: "本机 Orca", status: detail)],
                metadataFresh: false,
                diagnostics: diagnostics)
        }
    }

    public func enrich(
        sessions: inout [SessionRecord],
        sources: inout [SourceStatus],
        openMappings: [String: String],
        context: PluginContext,
        validateURL: (String) -> String?
    ) throws {
        lock.lock()
        let associations = lastScanAssociations
        lock.unlock()

        var mergedOrcaIDs = Set<String>()
        for index in sessions.indices
        where !sessions[index].id.hasPrefix("remote:")
            && !sessions[index].id.hasPrefix("orca:")
            && !sessions[index].id.hasPrefix("alma:")
            && sessions[index].source != "DeepSeek Harness"
            && sessions[index].source != "Botmux"
        {
            let id = sessions[index].id
            if let assoc = associations[id] {
                sessions[index].source = "Orca"
                sessions[index].openURL =
                    openMappings[id].flatMap(validateURL) ?? assoc.openURL
                sessions[index].openUnavailableReason = nil
                if let replyAt = assoc.lastAIReplyAt,
                    sessions[index].lastAIReplyAt.map({ replyAt > $0 }) ?? true
                {
                    sessions[index].lastAIReplyAt = replyAt
                    if let preview = assoc.lastAIReplyPreview {
                        sessions[index].lastAIReplyPreview = preview
                    }
                }
                if sessions[index].title.hasPrefix("未命名会话"), let title = assoc.title {
                    sessions[index].title = title
                }
                if sessions[index].cwd.isEmpty, let cwd = assoc.cwd {
                    sessions[index].cwd = cwd
                }
                mergedOrcaIDs.insert("orca:" + assoc.orcaSessionID)
            } else if sessions[index].source == "Orca" {
                sessions[index].source = "Codex"
                sessions[index].openURL =
                    openMappings[id].flatMap(validateURL)
                    ?? SourceOpening.codexURL(sessionID: id)
                sessions[index].openUnavailableReason =
                    sessions[index].openURL == nil
                    ? "尚无已核验的来源链接，可显式配置映射" : nil
            }
        }
        if !mergedOrcaIDs.isEmpty {
            sessions.removeAll { mergedOrcaIDs.contains($0.id) }
        }
    }

    public func validateOpenURL(_ urlString: String, context: PluginContext?) -> String? {
        guard urlString.count <= 4096,
            !urlString.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            let components = URLComponents(string: urlString), components.user == nil,
            components.password == nil, components.port == nil,
            components.scheme?.lowercased() == "orca",
            components.host?.lowercased() == "open",
            ["", "/"].contains(components.path), components.fragment == nil,
            let url = components.url
        else { return nil }
        if components.query == nil { return SourceOpening.orcaURL }
        guard let target = OrcaOpenTarget(url: url) else { return nil }
        if let context {
            let root = resolveRoot(context: context)
            guard target.dataDir == root.path else { return nil }
        }
        return target.urlString
    }

    public func openSessionURL(
        _ url: URL,
        context: PluginContext?,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        guard let application = SourceOpening.orcaApplication() else {
            completion(HuantaiError.sourceUnavailable("未找到已安装的 Orca 应用，请先安装。"))
            return
        }
        let operation = OrcaOpenOperation(completion: completion)
        let target = OrcaOpenTarget(url: url)
        NSWorkspace.shared.openApplication(at: application, configuration: .init()) { _, error in
            operation.launched(error: error, target: target)
        }
    }

    public func resolveOpenURL(
        for session: SessionRecord,
        explicitMapping: String?,
        context: PluginContext
    ) -> (url: String?, unavailableReason: String?) {
        if let explicitMapping, let valid = validateOpenURL(explicitMapping, context: context) {
            return (valid, nil)
        }
        if let existing = session.openURL, let valid = validateOpenURL(existing, context: context) {
            return (valid, nil)
        }
        return (SourceOpening.orcaURL, nil)
    }

    public func owns(session: SessionRecord) -> Bool {
        session.id.hasPrefix("orca:")
    }

    public func resetCache() {
        lock.lock()
        scanner.reset()
        lastScanAssociations = [:]
        lock.unlock()
    }

    private func resolveRoot(context: PluginContext) -> URL {
        (context.optionPath() ?? defaultDirectory ?? Self.defaultRoot(environment: context.environment))
            .resolvingSymlinksInPath().standardizedFileURL
    }
}

import AppKit
import Foundation
import HuantaiCore

/// Built-in session source plugin for official DeepSeek Harness (`~/.dsh`).
public final class DeepSeekHarnessPlugin: SessionSourcePlugin, @unchecked Sendable {
    public let manifest = PluginManifest(
        id: BuiltinPluginID.deepSeekHarness,
        name: "DeepSeek Harness",
        version: "1.0.0",
        description: "只读索引本机 DeepSeek Harness 会话（支持普通与 Zstandard 压缩）并通过桥接精确跳转",
        origin: .builtin,
        capabilities: [.sessionSource],
        openSchemes: ["dsh"],
        optionsSchema: [
            PluginOptionField(
                key: "home", label: "DeepSeek Harness 数据目录", type: .path, description: "默认 ~/.dsh")
        ],
        defaultEnabledInEssentials: true,
        defaultEnabledInAll: true,
        symbol: "sparkles")

    public let reportsDisabledStatus = true
    public let defaultDirectory: URL?
    private let scanner = DeepSeekHarnessScanner()
    private let lock = NSLock()

    public init(defaultDirectory: URL? = nil) {
        self.defaultDirectory = defaultDirectory
    }

    public static func defaultRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL
    {
        if let env = (environment["HUANTAI_DSH_HOME"] ?? environment["DSH_HOME"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !env.isEmpty
        {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            ".dsh", isDirectory: true)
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
            let sessions = result.sessions.map { session -> SessionRecord in
                var copy = session
                if copy.id.hasPrefix("dsh:") {
                    copy.openURL = SourceOpening.deepSeekHarnessURL(
                        sessionID: String(copy.id.dropFirst(4)), dataDirectory: root)
                    copy.openUnavailableReason = nil
                }
                return copy
            }
            let detail =
                result.unreadable == 0
                ? "已连接（只读）；\(result.sessions.count) 个会话"
                : "已读取 \(result.sessions.count) 个会话；\(result.unreadable) 个记录格式不支持或不可读"
            return SessionScanResult(
                sessions: sessions,
                sources: [SourceStatus(id: "deepseek-harness", name: "本机 DeepSeek Harness", status: detail)],
                metadataFresh: true,
                diagnostics: diagnostics)
        } catch {
            let previous = previousSessions.filter { owns(session: $0) }
            let detail = previous.isEmpty ? "未连接：会话目录不存在或不可读" : "会话目录暂不可读；显示上次缓存"
            return SessionScanResult(
                sessions: previous,
                sources: [SourceStatus(id: "deepseek-harness", name: "本机 DeepSeek Harness", status: detail)],
                metadataFresh: false,
                diagnostics: diagnostics)
        }
    }

    public func searchSessions(
        query: String,
        context: PluginContext,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> SessionSearchResult {
        let root = resolveRoot(context: context)
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("sessions").path) else {
            return SessionSearchResult()
        }
        do {
            return try DeepSeekHarnessScanner().search(query: query, home: root, isCancelled: isCancelled)
        } catch {
            return SessionSearchResult(warnings: ["DeepSeek Harness 正文搜索失败：\(error.localizedDescription)"])
        }
    }

    public func validateOpenURL(_ urlString: String, context: PluginContext?) -> String? {
        guard urlString.count <= 4096,
            !urlString.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            let components = URLComponents(string: urlString), components.user == nil,
            components.password == nil, components.port == nil,
            components.scheme?.lowercased() == "dsh",
            components.host?.lowercased() == "open",
            ["", "/"].contains(components.path), components.fragment == nil,
            let url = components.url
        else { return nil }
        if components.query == nil { return SourceOpening.deepSeekHarnessURL }
        guard let target = DeepSeekHarnessOpenTarget(url: url) else { return nil }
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
        guard let application = SourceOpening.deepSeekHarnessApplication() else {
            completion(HuantaiError.sourceUnavailable("未找到已安装的官方 DeepSeek Harness 应用，请先安装。"))
            return
        }
        let operation = DeepSeekHarnessOpenOperation(completion: completion)
        let target = DeepSeekHarnessOpenTarget(url: url)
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
        guard session.id.hasPrefix("dsh:") else { return (nil, nil) }
        return (
            SourceOpening.deepSeekHarnessURL(
                sessionID: String(session.id.dropFirst(4)), dataDirectory: resolveRoot(context: context)),
            nil
        )
    }

    public func owns(session: SessionRecord) -> Bool {
        session.source == "DeepSeek Harness" || session.id.hasPrefix("dsh:")
    }

    public func resetCache() {
        lock.lock()
        scanner.reset()
        lock.unlock()
    }

    private func resolveRoot(context: PluginContext) -> URL {
        (context.optionPath() ?? defaultDirectory ?? Self.defaultRoot(environment: context.environment))
            .resolvingSymlinksInPath().standardizedFileURL
    }
}

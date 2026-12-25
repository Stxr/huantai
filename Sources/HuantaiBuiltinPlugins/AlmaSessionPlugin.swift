import AppKit
import Foundation
import HuantaiCore

/// Built-in session source plugin reading Alma bridge snapshots and opening `alma://thread/...` links.
public final class AlmaSessionPlugin: SessionSourcePlugin, @unchecked Sendable {
    public let manifest = PluginManifest(
        id: BuiltinPluginID.alma,
        name: "Alma",
        version: "1.0.0",
        description: "通过内置 Hooks 实时同步本机 Alma 会话状态并直达对应对话",
        origin: .builtin,
        capabilities: [.sessionSource],
        openSchemes: ["alma"],
        defaultEnabledInEssentials: false,
        defaultEnabledInAll: false,
        symbol: "bubble.left")

    public init() {}

    public static func bridgeDirectory(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent("alma-bridge", isDirectory: true)
    }

    public func scanSessions(
        context: PluginContext,
        previousSessions: [SessionRecord],
        waitForRemote: Bool
    ) throws -> SessionScanResult {
        let bridgeDir = context.optionPath() ?? Self.bridgeDirectory(in: context.dataDirectory)
        var records: [SessionRecord]
        let status: String
        do {
            records = try AlmaBridge.read(from: bridgeDir).map { entry in
                let id = "alma:" + entry.id
                let tool =
                    entry.state == .running ? entry.tool.map(BuiltinSessionMetadata.cleanMetadata) : nil
                let model = entry.model.map(BuiltinSessionMetadata.cleanMetadata)
                let badge =
                    (entry.state == .running && tool?.isEmpty == false)
                    ? entry.state.title + " · " + tool! : entry.state.title
                let detail = model.map { "\(badge) · 模型 \($0)" } ?? badge
                return SessionRecord(
                    id: id,
                    title: BuiltinSessionMetadata.displayTitle(entry.title, id: id),
                    cwd: "",
                    source: "Alma",
                    machine: "本机",
                    lastAIReplyAt: Date(timeIntervalSince1970: entry.updatedAt),
                    lastAIReplyPreview: entry.preview.map(BuiltinSessionMetadata.cleanMetadata),
                    openURL: SourceOpening.almaURL(sessionID: entry.id),
                    tokenUsage: entry.usage,
                    statusBadge: badge,
                    statusDetail: detail)
            }
            status = "已连接（只读）"
        } catch {
            records = previousSessions.filter { $0.id.hasPrefix("alma:") }
            status = records.isEmpty ? "等待有效的 Alma 快照" : "Alma 快照暂不可读，显示上次缓存"
        }
        return SessionScanResult(
            sessions: records,
            sources: [SourceStatus(id: "alma", name: "本机 Alma", status: status)],
            metadataFresh: false)
    }

    public func validateOpenURL(_ urlString: String, context: PluginContext?) -> String? {
        guard urlString.count <= 4096,
            !urlString.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            let components = URLComponents(string: urlString), components.user == nil,
            components.password == nil, components.port == nil,
            components.scheme?.lowercased() == "alma"
        else { return nil }
        let canonical = SourceOpening.almaURL(sessionID: String(components.path.dropFirst()))
        return urlString == canonical ? canonical : nil
    }

    public func openSessionURL(
        _ url: URL,
        context: PluginContext?,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        guard let application = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            completion(HuantaiError.sourceUnavailable("未找到支持会话链接的 Alma 应用。"))
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init()) {
            _, error in completion(error)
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
        return (SourceOpening.almaURL(sessionID: session.nativeSessionID), nil)
    }

    public func owns(session: SessionRecord) -> Bool {
        session.id.hasPrefix("alma:")
    }
}

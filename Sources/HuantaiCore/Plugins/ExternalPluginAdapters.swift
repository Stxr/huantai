import AppKit
import Foundation

/// Adapts an installed external JS/TS plugin into Huantai's native `QuotaProviderPlugin`,
/// `SessionSourcePlugin`, and `ExtensionPlugin` protocols.
public final class ExternalJSPlugin: QuotaProviderPlugin, SessionSourcePlugin, ExtensionPlugin,
    @unchecked Sendable
{
    public let record: ExternalPluginRecord
    public var manifest: PluginManifest { record.manifest }
    private let host: ExternalPluginHost

    public init(record: ExternalPluginRecord, host: ExternalPluginHost = ExternalPluginHost()) {
        self.record = record
        self.host = host
    }

    public func fetchQuota(context: PluginContext) throws -> QuotaProviderSnapshot {
        guard record.capabilities.contains(.quota) else {
            throw PluginError.unsupportedCapability("插件 \(record.id) 未声明 quota 能力。")
        }
        var snapshot = try host.invoke(
            action: "fetchQuota",
            entry: record.resolvedEntryURL,
            pluginID: record.id,
            options: context.options,
            dataDirectory: context.dataDirectory,
            timeout: 20,
            as: QuotaProviderSnapshot.self)
        snapshot.pluginID = record.id
        if snapshot.name.isEmpty || snapshot.name == record.id {
            snapshot.name = record.name
        }
        return snapshot
    }

    public func scanSessions(
        context: PluginContext,
        previousSessions: [SessionRecord],
        waitForRemote: Bool
    ) throws -> SessionScanResult {
        guard record.capabilities.contains(.sessionSource) else {
            return SessionScanResult(sessions: [], sources: [], metadataFresh: false)
        }
        struct RawScanResponse: Decodable {
            var status: String
            var sessions: [RawExternalSession]
        }
        struct RawExternalSession: Decodable {
            var id: String
            var title: String
            var cwd: String
            var source: String
            var machine: String
            var lastAIReplyAt: Date?
            var lastAIReplyPreview: String?
            var openURL: String?
            var openUnavailableReason: String?
            var statusBadge: String?
            var statusDetail: String?
        }

        do {
            let response = try host.invoke(
                action: "scanSessions",
                entry: record.resolvedEntryURL,
                pluginID: record.id,
                options: context.options,
                dataDirectory: context.dataDirectory,
                timeout: 15,
                as: RawScanResponse.self)
            let sessions = response.sessions.map { item -> SessionRecord in
                var record = SessionRecord(
                    id: item.id,
                    title: item.title,
                    cwd: item.cwd,
                    source: item.source.isEmpty ? self.record.name : item.source,
                    machine: item.machine.isEmpty ? "本机" : item.machine,
                    lastAIReplyAt: item.lastAIReplyAt,
                    lastAIReplyPreview: item.lastAIReplyPreview,
                    openURL: item.openURL.flatMap { self.validateOpenURL($0, context: context) },
                    openUnavailableReason: item.openUnavailableReason)
                record.statusBadge = item.statusBadge
                record.statusDetail = item.statusDetail
                return record
            }
            let status = SourceStatus(id: "plugin-" + record.id, name: record.name, status: response.status)
            return SessionScanResult(sessions: sessions, sources: [status], metadataFresh: true)
        } catch {
            let cached = previousSessions.filter { owns(session: $0) }
            let statusText =
                cached.isEmpty
                ? "插件扫描失败：\(error.localizedDescription)"
                : "插件扫描失败（显示上次缓存）：\(error.localizedDescription)"
            let status = SourceStatus(id: "plugin-" + record.id, name: record.name, status: statusText)
            return SessionScanResult(sessions: cached, sources: [status], metadataFresh: false)
        }
    }

    public func searchSessions(
        query: String,
        context: PluginContext,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> SessionSearchResult {
        guard record.capabilities.contains(.sessionSource), !isCancelled() else {
            return SessionSearchResult()
        }
        struct RawSearchResponse: Decodable {
            var matchingIDs: [String]
            var warnings: [String]
        }
        do {
            let response = try host.invoke(
                action: "searchSessions",
                entry: record.resolvedEntryURL,
                pluginID: record.id,
                options: context.options,
                payload: ["query": .string(query)],
                dataDirectory: context.dataDirectory,
                timeout: 15,
                as: RawSearchResponse.self)
            return SessionSearchResult(
                matchingIDs: Set(response.matchingIDs),
                warnings: response.warnings)
        } catch {
            return SessionSearchResult(warnings: ["\(record.name) 正文搜索失败：\(error.localizedDescription)"])
        }
    }

    public func validateOpenURL(_ urlString: String, context: PluginContext?) -> String? {
        guard urlString.count <= 4096,
            !urlString.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            let components = URLComponents(string: urlString),
            components.user == nil, components.password == nil,
            let scheme = components.scheme?.lowercased(),
            record.openSchemes.contains(scheme),
            let url = components.url
        else { return nil }
        return url.absoluteString
    }

    public func openSessionURL(
        _ url: URL,
        context: PluginContext?,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        guard validateOpenURL(url.absoluteString, context: context) != nil else {
            completion(HuantaiError.invalidOpenURL)
            return
        }
        if let context {
            struct OpenResponse: Decodable {
                var handled: Bool
                var ok: Bool?
                var error: String?
            }
            if let response = try? host.invoke(
                action: "openSession",
                entry: record.resolvedEntryURL,
                pluginID: record.id,
                options: context.options,
                payload: ["url": .string(url.absoluteString)],
                dataDirectory: context.dataDirectory,
                timeout: 10,
                as: OpenResponse.self), response.handled
            {
                if response.ok == false {
                    completion(HuantaiError.sourceUnavailable(response.error ?? "插件打开会话失败。"))
                } else {
                    completion(nil)
                }
                return
            }
        }
        // Fallback: open validated custom scheme via NSWorkspace.
        if NSWorkspace.shared.open(url) {
            completion(nil)
        } else {
            completion(HuantaiError.sourceUnavailable("未找到可处理 \(url.scheme ?? ""):// 链接的应用。"))
        }
    }

    public func owns(session: SessionRecord) -> Bool {
        session.id.hasPrefix(record.id + ":")
    }
}

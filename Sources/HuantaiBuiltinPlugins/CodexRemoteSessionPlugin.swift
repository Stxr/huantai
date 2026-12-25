import Foundation
import HuantaiCore

/// Built-in session source plugin synchronizing Codex & Botmux sessions over SSH.
/// Stores its `RemoteTarget` list directly under `builtins["codex-remote"].options["targets"]` in `plugins.json`.
public final class CodexRemoteSessionPlugin: SessionSourcePlugin, @unchecked Sendable {
    public let manifest = PluginManifest(
        id: BuiltinPluginID.codexRemote,
        name: "远端 Codex (SSH)",
        version: "1.0.0",
        description: "通过 SSH 只读同步远端主机上的 Codex 与 Botmux 会话",
        origin: .builtin,
        capabilities: [.sessionSource],
        defaultEnabledInEssentials: true,
        defaultEnabledInAll: true,
        symbol: "server.rack")

    private let lock = NSLock()
    private var scannersByDataDir: [String: RemoteCodexScanner] = [:]
    private var overrideScanner: RemoteCodexScanner?
    private let customReader: RemoteCodexScanner.Reader?

    public convenience init() {
        self.init(reader: nil)
    }

    init(reader: RemoteCodexScanner.Reader?) {
        self.customReader = reader
    }

    func setScanner(_ scanner: RemoteCodexScanner) {
        lock.lock()
        overrideScanner = scanner
        lock.unlock()
    }

    public static func decodeTargets(from options: [String: JSONValue]) -> [RemoteTarget] {
        guard let value = options["targets"],
            let data = try? JSONEncoder().encode(value),
            let targets = try? JSONDecoder().decode([RemoteTarget].self, from: data)
        else { return [] }
        return targets
    }

    public static func encodeTargets(_ targets: [RemoteTarget]) throws -> JSONValue {
        let data = try JSONEncoder().encode(targets)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    public static func targets(in store: SessionStore) -> [RemoteTarget] {
        guard let options = try? store.pluginOptions(id: BuiltinPluginID.codexRemote) else { return [] }
        return decodeTargets(from: options)
    }

    public static func saveTarget(_ target: RemoteTarget, in store: SessionStore) throws {
        try target.validate()
        var current = targets(in: store)
        let prefix = target.identityPrefix
        current.removeAll { $0.id == target.id || $0.identityPrefix == prefix }
        current.append(target)
        let encoded = try encodeTargets(current)
        _ = try store.updatePluginOption(id: BuiltinPluginID.codexRemote, key: "targets", value: encoded)
        store.resetPluginCache(id: BuiltinPluginID.codexRemote, clearPersistedSessions: true)
    }

    public static func removeTarget(id: String, in store: SessionStore) throws {
        var current = targets(in: store)
        current.removeAll { $0.id == id }
        let value: JSONValue? = current.isEmpty ? nil : try encodeTargets(current)
        _ = try store.updatePluginOption(id: BuiltinPluginID.codexRemote, key: "targets", value: value)
        store.resetPluginCache(id: BuiltinPluginID.codexRemote, clearPersistedSessions: true)
    }

    private func scanner(for dataDirectory: URL) -> RemoteCodexScanner {
        lock.lock()
        defer { lock.unlock() }
        if let overrideScanner { return overrideScanner }
        let key = dataDirectory.standardizedFileURL.path
        if let existing = scannersByDataDir[key] { return existing }
        let topics = BotmuxTopics(directory: dataDirectory)
        let reader =
            customReader ?? { target in
                try RemoteCodexReader.read(target, topics: topics)
            }
        let created = RemoteCodexScanner(reader: reader)
        scannersByDataDir[key] = created
        return created
    }

    public func scanSessions(
        context: PluginContext,
        previousSessions: [SessionRecord],
        waitForRemote: Bool
    ) throws -> SessionScanResult {
        let targets = Self.decodeTargets(from: context.options)
        guard !targets.isEmpty else {
            return SessionScanResult(sessions: [], sources: [], metadataFresh: false)
        }
        let remoteScanner = scanner(for: context.dataDirectory)
        var sessions: [SessionRecord] = []
        var sources: [SourceStatus] = []

        for target in targets {
            let cached = previousSessions.filter { $0.id.hasPrefix(RemoteCodexReader.prefix(target)) }
            let result = remoteScanner.scan(target, cached: cached, wait: waitForRemote)
            sessions.append(
                contentsOf: result.sessions.map { session in
                    var value = session
                    value.title = BuiltinSessionMetadata.displayTitle(value.title, id: value.id)
                    value.cwd = BuiltinSessionMetadata.cleanMetadata(value.cwd)
                    return value
                })
            sources.append(SourceStatus(id: "remote-" + target.id, name: target.name, status: result.status))
        }
        return SessionScanResult(sessions: sessions, sources: sources, metadataFresh: false)
    }

    public func searchSessions(
        query: String,
        context: PluginContext,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> SessionSearchResult {
        var result = SessionSearchResult()
        for target in Self.decodeTargets(from: context.options) {
            if isCancelled() { return result }
            do {
                let found = try RemoteCodexReader.search(target, query: query, isCancelled: isCancelled)
                result.merge(found)
            } catch {
                if !isCancelled() {
                    result.warnings.append("\(target.name) 正文搜索失败：\(error.localizedDescription)")
                }
            }
        }
        return result
    }

    public func resolveOpenURL(
        for session: SessionRecord,
        explicitMapping: String?,
        context: PluginContext
    ) -> (url: String?, unavailableReason: String?) {
        let targets = Self.decodeTargets(from: context.options)
        let updated: SessionRecord
        if let target = targets.first(where: { session.id.hasPrefix(RemoteCodexReader.prefix($0)) }) {
            updated = RemoteCodexReader.applyingBotmuxPreference(session, target: target)
        } else {
            updated = session
        }
        if let explicitMapping {
            return (explicitMapping, nil)
        }
        return (updated.openURL, updated.openUnavailableReason)
    }

    public func owns(session: SessionRecord) -> Bool {
        session.id.hasPrefix("remote:")
    }
}

extension SessionStore {
    var remoteScanner: RemoteCodexScanner {
        get { RemoteCodexScanner { _ in [] } }
        set {
            if let plugin = pluginRegistry.builtin(id: BuiltinPluginID.codexRemote)
                as? CodexRemoteSessionPlugin
            {
                plugin.setScanner(newValue)
            }
        }
    }
}

import Foundation

/// Runtime context supplied to every plugin invocation (both built-in and external JS/TS).
public struct PluginContext: Sendable {
    public var dataDirectory: URL
    public var options: [String: JSONValue]
    public var environment: [String: String]

    public init(
        dataDirectory: URL,
        options: [String: JSONValue] = [:],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.dataDirectory = dataDirectory
        self.options = options
        self.environment = environment
    }

    public func optionPath(key: String = "home") -> URL? {
        guard let raw = options[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
    }
}

/// Base protocol implemented by all Huantai plugins (built-in Swift plugins & external JS/TS adapters).
public protocol HuantaiPlugin: Sendable {
    var manifest: PluginManifest { get }
}

/// Provides quota / token-plan usage tracking (built-in or external company Token Plan).
public protocol QuotaProviderPlugin: HuantaiPlugin {
    func fetchQuota(context: PluginContext) throws -> QuotaProviderSnapshot

    /// Optional offline snapshot importer (for `ht usage import`).
    func importOfflineSnapshot(from data: Data, importedAt: Date) throws -> QuotaProviderSnapshot?
}

extension QuotaProviderPlugin {
    public func importOfflineSnapshot(from data: Data, importedAt: Date) throws -> QuotaProviderSnapshot? {
        nil
    }
}

/// Result returned by a SessionSourcePlugin scan.
public struct SessionScanResult: Sendable {
    public var sessions: [SessionRecord]
    public var sources: [SourceStatus]
    public var metadataFresh: Bool
    public var diagnostics: ScanDiagnostics

    public init(
        sessions: [SessionRecord],
        sources: [SourceStatus],
        metadataFresh: Bool = true,
        diagnostics: ScanDiagnostics = ScanDiagnostics()
    ) {
        self.sessions = sessions
        self.sources = sources
        self.metadataFresh = metadataFresh
        self.diagnostics = diagnostics
    }
}

/// Provides session discovery, optional full-text message search, and optional custom URL validation/opening.
public protocol SessionSourcePlugin: HuantaiPlugin {
    /// Whether the plugin emits a "已关闭" status entry when disabled in `plugins.json`.
    var reportsDisabledStatus: Bool { get }

    /// Scan sessions from this source. `previousSessions` contains cached rows from the last snapshot
    /// for graceful fallback when a source is temporarily unreadable.
    func scanSessions(
        context: PluginContext,
        previousSessions: [SessionRecord],
        waitForRemote: Bool
    ) throws -> SessionScanResult

    /// Optional full-text search across session bodies.
    func searchSessions(
        query: String,
        context: PluginContext,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> SessionSearchResult

    /// Validate and canonicalize an open URL belonging to this plugin's scheme(s).
    func validateOpenURL(_ urlString: String, context: PluginContext?) -> String?

    /// Open a previously validated URL belonging to this plugin.
    func openSessionURL(
        _ url: URL,
        context: PluginContext?,
        completion: @escaping @Sendable (Error?) -> Void
    )

    /// Derive/refresh canonical open URL for a session owned by this plugin during snapshot load.
    func resolveOpenURL(
        for session: SessionRecord,
        explicitMapping: String?,
        context: PluginContext
    ) -> (url: String?, unavailableReason: String?)

    /// Optional sanitization hook for cached sessions owned by this plugin during snapshot load.
    func sanitizeCachedSession(_ session: inout SessionRecord, context: PluginContext)

    /// Whether this plugin owns a given session record (used for openURL resolution, cache resets, etc.).
    func owns(session: SessionRecord) -> Bool

    /// Reset any in-memory scan caches (e.g. when the user switches a source option/directory).
    func resetCache()
}

extension SessionSourcePlugin {
    public var reportsDisabledStatus: Bool { false }

    public func searchSessions(
        query: String,
        context: PluginContext,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> SessionSearchResult {
        SessionSearchResult()
    }

    public func validateOpenURL(_ urlString: String, context: PluginContext?) -> String? { nil }

    public func openSessionURL(
        _ url: URL,
        context: PluginContext?,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        completion(HuantaiError.invalidOpenURL)
    }

    public func resolveOpenURL(
        for session: SessionRecord,
        explicitMapping: String?,
        context: PluginContext
    ) -> (url: String?, unavailableReason: String?) {
        if let explicitMapping, let validated = validateOpenURL(explicitMapping, context: context) {
            return (validated, nil)
        }
        if let existing = session.openURL, let validated = validateOpenURL(existing, context: context) {
            return (validated, nil)
        }
        return (nil, session.openUnavailableReason)
    }

    public func sanitizeCachedSession(_ session: inout SessionRecord, context: PluginContext) {}

    public func owns(session: SessionRecord) -> Bool {
        session.id.hasPrefix(manifest.id + ":") || session.source == manifest.name
    }

    public func resetCache() {}
}

/// Enriches or re-routes sessions discovered by other SessionSourcePlugins.
public protocol SessionEnricherPlugin: HuantaiPlugin {
    /// Enrichment priority (lower runs earlier).
    var enrichOrder: Int { get }

    func enrich(
        sessions: inout [SessionRecord],
        sources: inout [SourceStatus],
        openMappings: [String: String],
        context: PluginContext,
        validateURL: (String) -> String?
    ) throws

    func validateOpenURL(_ urlString: String, context: PluginContext?) -> String?

    func openSessionURL(
        _ url: URL,
        context: PluginContext?,
        completion: @escaping @Sendable (Error?) -> Void
    )
}

extension SessionEnricherPlugin {
    public var enrichOrder: Int { 50 }
    public func validateOpenURL(_ urlString: String, context: PluginContext?) -> String? { nil }
    public func openSessionURL(
        _ url: URL,
        context: PluginContext?,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        completion(HuantaiError.invalidOpenURL)
    }
}

/// App-level optional extension module, toggleable via `plugins.json`, `ht plugin builtin`, and Settings.
public protocol ExtensionPlugin: HuantaiPlugin {}

public struct BasicExtensionPlugin: ExtensionPlugin {
    public let manifest: PluginManifest
    public init(manifest: PluginManifest) {
        self.manifest = manifest
    }
}

public enum PluginError: LocalizedError, Equatable {
    case pluginNotFound(String)
    case invalidManifest(String)
    case duplicatePluginID(String)
    case runtimeUnavailable(String)
    case installFailed(String)
    case executionFailed(String)
    case timeout
    case responseTooLarge
    case invalidResponse(String)
    case unsupportedCapability(String)

    public var errorDescription: String? {
        switch self {
        case .pluginNotFound(let id): return "未找到插件：\(id)"
        case .invalidManifest(let reason): return "插件清单无效：\(reason)"
        case .duplicatePluginID(let id): return "插件 ID 冲突：\(id)"
        case .runtimeUnavailable(let detail): return "未找到可用的 JS/TS 插件运行时（bun 或 node）：\(detail)"
        case .installFailed(let reason): return "插件安装失败：\(reason)"
        case .executionFailed(let reason): return "插件执行失败：\(reason)"
        case .timeout: return "插件执行超时。"
        case .responseTooLarge: return "插件返回数据超出安全限制。"
        case .invalidResponse(let reason): return "插件返回格式无效：\(reason)"
        case .unsupportedCapability(let reason): return reason
        }
    }
}

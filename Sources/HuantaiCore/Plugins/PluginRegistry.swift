import Foundation

/// Central runtime registry for all built-in and external plugins (modeled after Magpie's `pluginrt`).
///
/// `HuantaiCore` stays completely free of hardcoded external integrations. Built-in plugins register
/// themselves through `PluginRegistry.registerDefaultBuiltins(_:)` (called by `HuantaiBuiltinPlugins`)
/// or directly via `registry.register(plugin)`.
public final class PluginRegistry: @unchecked Sendable {
    private static let defaultsLock = NSLock()
    private static var defaultBuilders: [@Sendable (PluginRegistry) -> Void] = []

    /// Registers a builder that populates every default `PluginRegistry` with built-in plugins.
    public static func setDefaultBuiltinBuilder(_ builder: @escaping @Sendable (PluginRegistry) -> Void) {
        defaultsLock.lock()
        defaultBuilders = [builder]
        defaultsLock.unlock()
    }

    /// Creates a new registry pre-populated with any registered default built-in plugins.
    public static func makeDefault() -> PluginRegistry {
        let registry = PluginRegistry()
        defaultsLock.lock()
        let builders = defaultBuilders
        defaultsLock.unlock()
        for builder in builders {
            builder(registry)
        }
        return registry
    }

    private let lock = NSLock()
    private var orderedIDs: [String] = []
    private var builtins: [String: any HuantaiPlugin] = [:]

    public init() {}

    public func register(_ plugin: any HuantaiPlugin) {
        lock.lock()
        defer { lock.unlock() }
        let id = plugin.manifest.id
        if builtins[id] == nil {
            orderedIDs.append(id)
        }
        builtins[id] = plugin
    }

    public var builtinPlugins: [any HuantaiPlugin] {
        lock.lock()
        defer { lock.unlock() }
        return orderedIDs.compactMap { builtins[$0] }
    }

    public func builtin(id: String) -> (any HuantaiPlugin)? {
        lock.lock()
        defer { lock.unlock() }
        return builtins[id]
    }

    /// Returns all plugins (built-in + installed external JS/TS plugins) according to `config`.
    public func allPlugins(
        config: PluginConfigFile,
        host: ExternalPluginHost = ExternalPluginHost()
    ) -> [any HuantaiPlugin] {
        let externalAdapters: [any HuantaiPlugin] = config.external.map {
            ExternalJSPlugin(record: $0, host: host)
        }
        return builtinPlugins + externalAdapters
    }

    public func activePlugins(
        config: PluginConfigFile,
        host: ExternalPluginHost = ExternalPluginHost()
    ) -> [any HuantaiPlugin] {
        allPlugins(config: config, host: host).filter { config.isPluginEnabled($0.manifest) }
    }

    public func activeQuotaPlugins(
        config: PluginConfigFile,
        host: ExternalPluginHost = ExternalPluginHost()
    ) -> [any QuotaProviderPlugin] {
        activePlugins(config: config, host: host).compactMap { $0 as? any QuotaProviderPlugin }
    }

    public func allSessionSourcePlugins(
        config: PluginConfigFile,
        host: ExternalPluginHost = ExternalPluginHost()
    ) -> [any SessionSourcePlugin] {
        allPlugins(config: config, host: host).compactMap { $0 as? any SessionSourcePlugin }
    }

    public func activeSessionSourcePlugins(
        config: PluginConfigFile,
        host: ExternalPluginHost = ExternalPluginHost()
    ) -> [any SessionSourcePlugin] {
        activePlugins(config: config, host: host).compactMap { $0 as? any SessionSourcePlugin }
    }

    public func activeSessionEnricherPlugins(
        config: PluginConfigFile,
        host: ExternalPluginHost = ExternalPluginHost()
    ) -> [any SessionEnricherPlugin] {
        activePlugins(config: config, host: host)
            .compactMap { $0 as? any SessionEnricherPlugin }
            .sorted { $0.enrichOrder < $1.enrichOrder }
    }

    public func isExtensionEnabled(id: String, config: PluginConfigFile) -> Bool {
        if let plugin = builtin(id: id) {
            return config.isPluginEnabled(plugin.manifest)
        }
        if let external = config.external.first(where: { $0.id == id }) {
            return external.enabled
        }
        return false
    }

    /// Validates a URL against every registered plugin (built-in + external).
    public func validateOpenURL(
        _ urlString: String,
        config: PluginConfigFile,
        context: PluginContext? = nil,
        host: ExternalPluginHost = ExternalPluginHost()
    ) -> String? {
        for plugin in allPlugins(config: config, host: host) {
            if let source = plugin as? any SessionSourcePlugin,
                let validated = source.validateOpenURL(urlString, context: context)
            {
                return validated
            }
            if let enricher = plugin as? any SessionEnricherPlugin,
                let validated = enricher.validateOpenURL(urlString, context: context)
            {
                return validated
            }
        }
        return nil
    }

    /// Opens a URL via whichever registered plugin claims its scheme.
    public func openURL(
        _ url: URL,
        config: PluginConfigFile,
        context: PluginContext? = nil,
        host: ExternalPluginHost = ExternalPluginHost(),
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        let scheme = url.scheme?.lowercased() ?? ""
        for plugin in allPlugins(config: config, host: host) {
            guard plugin.manifest.openSchemes.contains(scheme) else { continue }
            if let source = plugin as? any SessionSourcePlugin,
                source.validateOpenURL(url.absoluteString, context: context) != nil
            {
                source.openSessionURL(url, context: context, completion: completion)
                return
            }
            if let enricher = plugin as? any SessionEnricherPlugin,
                enricher.validateOpenURL(url.absoluteString, context: context) != nil
            {
                enricher.openSessionURL(url, context: context, completion: completion)
                return
            }
        }
        completion(HuantaiError.invalidOpenURL)
    }

    public func allowedOpenSchemes(config: PluginConfigFile) -> [String] {
        var seen = Set<String>()
        var schemes: [String] = []
        for plugin in allPlugins(config: config) {
            for scheme in plugin.manifest.openSchemes where seen.insert(scheme).inserted {
                schemes.append(scheme)
            }
        }
        return schemes
    }

    /// Produces a Magpie-style dump report detailing every built-in and external plugin.
    public func dumpReport(
        configStore: PluginConfigurationStore,
        config: PluginConfigFile,
        host: ExternalPluginHost = ExternalPluginHost()
    ) -> PluginDumpReport {
        var items: [PluginDumpItem] = []
        for plugin in builtinPlugins {
            let manifest = plugin.manifest
            let resolved = config.resolveBuiltinEnabled(for: manifest)
            items.append(
                PluginDumpItem(
                    id: manifest.id,
                    name: manifest.name,
                    version: manifest.version,
                    origin: .builtin,
                    capabilities: manifest.capabilities,
                    enabled: resolved.enabled,
                    enabledSource: resolved.source,
                    state: resolved.enabled ? "active" : "disabled",
                    options: config.resolvedOptions(for: manifest),
                    source: nil))
        }
        for record in config.external {
            let entryExists = FileManager.default.fileExists(atPath: record.resolvedEntryURL.path)
            let state = !record.enabled ? "disabled" : (entryExists ? "active" : "unavailable")
            items.append(
                PluginDumpItem(
                    id: record.id,
                    name: record.name,
                    version: record.version,
                    origin: .external,
                    capabilities: record.capabilities,
                    enabled: record.enabled,
                    enabledSource: "external",
                    state: state,
                    options: config.resolvedOptions(for: record.manifest),
                    source: record.source))
        }
        return PluginDumpReport(
            file: configStore.fileURL.path,
            exists: configStore.fileExists(),
            api: config.api,
            preset: config.preset,
            runtime: host.detectRuntime()?.displayName,
            plugins: items)
    }
}

import Darwin
import Foundation

public struct PluginTestResult: Codable, Sendable, Equatable {
    public var pluginID: String
    public var name: String
    public var origin: PluginOrigin
    public var capabilities: [PluginCapability]
    public var quota: QuotaProviderSnapshot?
    public var sessionCount: Int?
    public var sourceStatus: String?
    public var durationMilliseconds: Double

    public init(
        pluginID: String,
        name: String,
        origin: PluginOrigin,
        capabilities: [PluginCapability],
        quota: QuotaProviderSnapshot? = nil,
        sessionCount: Int? = nil,
        sourceStatus: String? = nil,
        durationMilliseconds: Double
    ) {
        self.pluginID = pluginID
        self.name = name
        self.origin = origin
        self.capabilities = capabilities
        self.quota = quota
        self.sessionCount = sessionCount
        self.sourceStatus = sourceStatus
        self.durationMilliseconds = durationMilliseconds
    }
}

/// Core session index, quota aggregator, and plugin orchestrator.
/// Zero hardcoded external product knowledge: every built-in and third-party integration runs
/// uniformly through `PluginRegistry` and `plugins.json`.
public final class SessionStore: @unchecked Sendable {
    public let dataDirectory: URL
    public let pluginRegistry: PluginRegistry
    public let pluginConfigStore: PluginConfigurationStore
    public let pluginHost: ExternalPluginHost
    private let mutex = NSLock()
    private let usageMutex = NSLock()
    private let fileManager = FileManager.default
    private var decodedFiles: [String: (stamp: FileStamp, value: Any)] = [:]

    public init(
        dataDirectory: URL? = nil,
        registry: PluginRegistry? = nil,
        pluginHost: ExternalPluginHost = ExternalPluginHost()
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configuredHome = ProcessInfo.processInfo.environment["HUANTAI_HOME"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        self.dataDirectory =
            dataDirectory ?? configuredHome
            ?? home.appendingPathComponent("Library/Application Support/huantai", isDirectory: true)
        self.pluginRegistry = registry ?? PluginRegistry.makeDefault()
        self.pluginConfigStore = PluginConfigurationStore(dataDirectory: self.dataDirectory)
        self.pluginHost = pluginHost
    }

    public func makePluginContext(
        for manifest: PluginManifest,
        pluginConfig: PluginConfigFile
    ) -> PluginContext {
        PluginContext(
            dataDirectory: dataDirectory,
            options: pluginConfig.resolvedOptions(for: manifest),
            environment: ProcessInfo.processInfo.environment)
    }

    // MARK: - Plugin Management

    public func pluginConfig() throws -> PluginConfigFile {
        try pluginConfigStore.load()
    }

    public func pluginDump() throws -> PluginDumpReport {
        let config = try pluginConfig()
        return pluginRegistry.dumpReport(configStore: pluginConfigStore, config: config, host: pluginHost)
    }

    public func isPluginEnabled(id: String) -> Bool {
        guard let config = try? pluginConfig() else {
            return pluginRegistry.builtin(id: id)?.manifest.defaultEnabled(for: .all) ?? false
        }
        if let plugin = pluginRegistry.builtin(id: id) {
            return config.isPluginEnabled(plugin.manifest)
        }
        return config.external.first(where: { $0.id == id })?.enabled ?? false
    }

    public func isExtensionEnabled(id: String) -> Bool {
        guard let config = try? pluginConfig() else {
            return pluginRegistry.builtin(id: id)?.manifest.defaultEnabled(for: .all) ?? true
        }
        return pluginRegistry.isExtensionEnabled(id: id, config: config)
    }

    public func pluginOptions(id: String) throws -> [String: JSONValue] {
        let config = try pluginConfig()
        if let plugin = pluginRegistry.builtin(id: id) {
            return config.resolvedOptions(for: plugin.manifest)
        }
        if let ext = config.external.first(where: { $0.id == id }) {
            return config.resolvedOptions(for: ext.manifest)
        }
        throw PluginError.pluginNotFound(id)
    }

    @discardableResult
    public func setPluginEnabled(id: String, enabled: Bool) throws -> PluginConfigFile {
        let isBuiltin = pluginRegistry.builtin(id: id) != nil
        return try pluginConfigStore.mutate { config in
            if isBuiltin {
                var entry = config.builtins[id] ?? PluginConfigEntry()
                entry.enabled = enabled
                config.builtins[id] = entry
            } else if let idx = config.external.firstIndex(where: { $0.id == id }) {
                config.external[idx].enabled = enabled
            } else {
                throw PluginError.pluginNotFound(id)
            }
        }
    }

    @discardableResult
    public func setPluginPreset(_ preset: PluginPreset) throws -> PluginConfigFile {
        try pluginConfigStore.mutate { config in
            config.preset = preset
            for (id, var entry) in config.builtins {
                entry.enabled = nil
                if entry.options == nil || entry.options?.isEmpty == true {
                    config.builtins.removeValue(forKey: id)
                } else {
                    config.builtins[id] = entry
                }
            }
        }
    }

    @discardableResult
    public func setPluginOptions(id: String, options: [String: JSONValue]?) throws -> PluginConfigFile {
        let isBuiltin = pluginRegistry.builtin(id: id) != nil
        let updated = try pluginConfigStore.mutate { config in
            if isBuiltin {
                var entry = config.builtins[id] ?? PluginConfigEntry()
                entry.options = options?.isEmpty == true ? nil : options
                config.builtins[id] = entry
            } else if let idx = config.external.firstIndex(where: { $0.id == id }) {
                config.external[idx].options = options ?? [:]
            } else {
                throw PluginError.pluginNotFound(id)
            }
        }
        resetPluginCache(id: id, clearPersistedSessions: false)
        return updated
    }

    @discardableResult
    public func updatePluginOption(id: String, key: String, value: JSONValue?) throws -> PluginConfigFile {
        let isBuiltin = pluginRegistry.builtin(id: id) != nil
        var changed = false
        let updated = try pluginConfigStore.mutate { config in
            if isBuiltin {
                var entry = config.builtins[id] ?? PluginConfigEntry()
                var opts = entry.options ?? [:]
                if opts[key] != value { changed = true }
                if let value { opts[key] = value } else { opts.removeValue(forKey: key) }
                entry.options = opts.isEmpty ? nil : opts
                config.builtins[id] = entry
            } else if let idx = config.external.firstIndex(where: { $0.id == id }) {
                if config.external[idx].options[key] != value { changed = true }
                if let value {
                    config.external[idx].options[key] = value
                } else {
                    config.external[idx].options.removeValue(forKey: key)
                }
            } else {
                throw PluginError.pluginNotFound(id)
            }
        }
        if changed {
            resetPluginCache(id: id, clearPersistedSessions: key == "home")
        }
        return updated
    }

    public func resetPluginCache(id: String, clearPersistedSessions: Bool = false) {
        if let sourcePlugin = pluginRegistry.builtin(id: id) as? any SessionSourcePlugin {
            sourcePlugin.resetCache()
            if clearPersistedSessions {
                try? withStoreLock {
                    if var snapshot = try load(IndexSnapshot.self, name: "index.json") {
                        snapshot.sessions.removeAll { sourcePlugin.owns(session: $0) }
                        try save(snapshot, name: "index.json")
                    }
                }
            }
        }
    }

    @discardableResult
    public func installExternalPlugin(specifier: String) throws -> ExternalPluginRecord {
        let builtinIDs = Set(pluginRegistry.builtinPlugins.map(\.manifest.id))
        let installer = ExternalPluginInstaller(dataDirectory: dataDirectory, host: pluginHost)
        let record = try installer.install(specifier: specifier, reservedIDs: builtinIDs)
        try pluginConfigStore.mutate { config in
            if let existing = config.external.firstIndex(where: { $0.id == record.id }) {
                var preserved = record
                preserved.options = config.external[existing].options
                config.external[existing] = preserved
            } else {
                config.external.append(record)
            }
        }
        return record
    }

    public func removeExternalPlugin(id: String) throws {
        var removed: ExternalPluginRecord?
        try pluginConfigStore.mutate { config in
            guard let idx = config.external.firstIndex(where: { $0.id == id }) else {
                throw PluginError.pluginNotFound(id)
            }
            removed = config.external.remove(at: idx)
        }
        if let removed {
            let installer = ExternalPluginInstaller(dataDirectory: dataDirectory, host: pluginHost)
            try installer.remove(record: removed)
            try? withStoreLock {
                if var snapshot = try load(IndexSnapshot.self, name: "index.json") {
                    snapshot.sessions.removeAll { $0.id.hasPrefix(id + ":") }
                    snapshot.sources.removeAll { $0.id == "plugin-" + id }
                    try save(snapshot, name: "index.json")
                }
            }
            try? withUsageLock {
                if var usage = try loadUsageFile() {
                    usage.providers.removeAll { $0.pluginID == id }
                    try saveUsageFile(usage)
                }
            }
        }
    }

    /// Runs a single plugin (built-in or external) on demand and returns its parsed result for verification.
    public func testPlugin(id: String) throws -> PluginTestResult {
        let started = ProcessInfo.processInfo.systemUptime
        let config = try pluginConfig()
        guard
            let plugin = pluginRegistry.allPlugins(config: config, host: pluginHost)
                .first(where: { $0.manifest.id == id })
        else {
            throw PluginError.pluginNotFound(id)
        }
        let context = makePluginContext(for: plugin.manifest, pluginConfig: config)
        var quotaResult: QuotaProviderSnapshot?
        var sessionCount: Int?
        var sourceStatus: String?
        if let quotaPlugin = plugin as? any QuotaProviderPlugin,
            plugin.manifest.capabilities.contains(.quota)
        {
            quotaResult = try quotaPlugin.fetchQuota(context: context)
        }
        if let sessionPlugin = plugin as? any SessionSourcePlugin,
            plugin.manifest.capabilities.contains(.sessionSource)
        {
            let scanned = try sessionPlugin.scanSessions(
                context: context, previousSessions: [], waitForRemote: true)
            sessionCount = scanned.sessions.count
            sourceStatus = scanned.sources.map(\.status).joined(separator: "；")
        }
        let duration = (ProcessInfo.processInfo.systemUptime - started) * 1000
        return PluginTestResult(
            pluginID: plugin.manifest.id,
            name: plugin.manifest.name,
            origin: plugin.manifest.origin,
            capabilities: plugin.manifest.capabilities,
            quota: quotaResult,
            sessionCount: sessionCount,
            sourceStatus: sourceStatus,
            durationMilliseconds: duration)
    }

    // MARK: - Session Scanning & Refresh

    public func refresh(waitForRemote: Bool = false) throws -> IndexSnapshot {
        let started = ProcessInfo.processInfo.systemUptime
        return try withStoreLock {
            let preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            let config = try pluginConfigStore.load()
            let previousSnapshot = try? load(IndexSnapshot.self, name: "index.json")
            let previousSessions = previousSnapshot?.sessions ?? []
            var sources: [SourceStatus] = []
            var sessions: [SessionRecord] = []
            var snapshotDate = Date()
            var metadataFresh = false
            var diagnostics = ScanDiagnostics()

            let allSourcePlugins = pluginRegistry.allSessionSourcePlugins(
                config: config, host: pluginHost)

            for plugin in allSourcePlugins {
                let enabled = config.isPluginEnabled(plugin.manifest)
                let context = makePluginContext(for: plugin.manifest, pluginConfig: config)
                if !enabled {
                    if plugin.reportsDisabledStatus {
                        sources.append(
                            SourceStatus(
                                id: plugin.manifest.id,
                                name: plugin.manifest.name,
                                status: "已关闭"))
                    }
                    continue
                }
                do {
                    let result = try plugin.scanSessions(
                        context: context, previousSessions: previousSessions, waitForRemote: waitForRemote)
                    sessions.append(contentsOf: result.sessions)
                    sources.append(contentsOf: result.sources)
                    if result.metadataFresh { metadataFresh = true }
                    diagnostics.unchangedFiles += result.diagnostics.unchangedFiles
                    diagnostics.fullReadFiles += result.diagnostics.fullReadFiles
                    diagnostics.appendedFiles += result.diagnostics.appendedFiles
                    diagnostics.bytesRead += result.diagnostics.bytesRead
                } catch {
                    let cached = previousSessions.filter { plugin.owns(session: $0) }
                    sessions.append(contentsOf: cached)
                    let statusID =
                        plugin.manifest.origin == .external
                        ? "plugin-" + plugin.manifest.id : plugin.manifest.id
                    let statusText =
                        cached.isEmpty
                        ? "未连接：\(error.localizedDescription)"
                        : "暂不可读，显示上次缓存：\(error.localizedDescription)"
                    sources.append(SourceStatus(id: statusID, name: plugin.manifest.name, status: statusText))
                }
            }

            let enrichers = pluginRegistry.activeSessionEnricherPlugins(
                config: config, host: pluginHost)
            for enricher in enrichers {
                let context = makePluginContext(for: enricher.manifest, pluginConfig: config)
                try? enricher.enrich(
                    sessions: &sessions,
                    sources: &sources,
                    openMappings: preferences.openMappings,
                    context: context,
                    validateURL: { raw in
                        self.validateURL(raw, config: config, enforceContext: true)
                    })
            }

            let activeSourcePlugins = pluginRegistry.activeSessionSourcePlugins(
                config: config, host: pluginHost)
            for index in sessions.indices {
                let id = sessions[index].id
                sessions[index].isFavorite = preferences.favorites.contains(id)
                sessions[index].isCompleted = preferences.completed.contains(id)
                if let explicit = preferences.openMappings[id],
                    let validated = validateURL(explicit, config: config, enforceContext: true)
                {
                    sessions[index].openURL = validated
                    sessions[index].openUnavailableReason = nil
                    continue
                }
                if sessions[index].openURL == nil,
                    let owner = activeSourcePlugins.first(where: { $0.owns(session: sessions[index]) })
                {
                    let ctx = makePluginContext(for: owner.manifest, pluginConfig: config)
                    let resolved = owner.resolveOpenURL(
                        for: sessions[index],
                        explicitMapping: preferences.openMappings[id],
                        context: ctx)
                    sessions[index].openURL = resolved.url
                    sessions[index].openUnavailableReason = resolved.unavailableReason
                }
            }

            let usage = cachedUsage()
            let sortedSessions = sessions.sorted(by: SessionRecord.aiReplyOrder)
            let schemes = pluginRegistry.allowedOpenSchemes(config: config)
            let unchanged =
                previousSnapshot.map {
                    $0.sessions == sortedSessions && $0.sources == sources && $0.usage == usage
                        && $0.allowedOpenSchemes == schemes
                } ?? false
            if metadataFresh { snapshotDate = Date() }
            diagnostics.durationMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
            var snapshot = IndexSnapshot(
                sessions: sortedSessions,
                usage: usage,
                sources: sources,
                updatedAt: unchanged ? previousSnapshot!.updatedAt : snapshotDate,
                scan: diagnostics,
                allowedOpenSchemes: schemes)
            if !unchanged { try save(snapshot, name: "index.json") }
            snapshot.scan?.durationMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
            decodedFiles["index.json"]?.value = snapshot
            return snapshot
        }
    }

    public func refreshPlugin(id: String, fallbackToFull: Bool = false) throws -> IndexSnapshot {
        let started = ProcessInfo.processInfo.systemUptime
        var needsFullRefresh = false
        let updated: IndexSnapshot? = try withStoreLock {
            let config = try pluginConfigStore.load()
            let previous = try load(IndexSnapshot.self, name: "index.json")
            guard
                let plugin = pluginRegistry.allPlugins(config: config, host: pluginHost)
                    .first(where: { $0.manifest.id == id })
            else {
                if fallbackToFull {
                    needsFullRefresh = true
                    return nil
                }
                return previous
                    ?? IndexSnapshot(sessions: [], usage: cachedUsage(), sources: [], updatedAt: Date())
            }
            let enabled = config.isPluginEnabled(plugin.manifest)
            if fallbackToFull && (!enabled || previous == nil) {
                needsFullRefresh = true
                return nil
            }
            var snapshot =
                previous
                ?? IndexSnapshot(
                    sessions: [], usage: cachedUsage(), sources: [], updatedAt: Date())
            let previousSessions = snapshot.sessions
            let previousSources = snapshot.sources
            let preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            let context = makePluginContext(for: plugin.manifest, pluginConfig: config)
            var diagnostics = ScanDiagnostics()

            if let sourcePlugin = plugin as? any SessionSourcePlugin {
                snapshot.sessions.removeAll { sourcePlugin.owns(session: $0) }
                snapshot.sources.removeAll { $0.id == id || $0.id == "plugin-" + id }
                if enabled {
                    let result = try sourcePlugin.scanSessions(
                        context: context, previousSessions: previousSessions, waitForRemote: false)
                    diagnostics = result.diagnostics
                    for var session in result.sessions {
                        session.isFavorite = preferences.favorites.contains(session.id)
                        session.isCompleted = preferences.completed.contains(session.id)
                        let resolved = sourcePlugin.resolveOpenURL(
                            for: session,
                            explicitMapping: preferences.openMappings[session.id],
                            context: context)
                        session.openURL = resolved.url
                        session.openUnavailableReason = resolved.unavailableReason
                        snapshot.sessions.append(session)
                    }
                    snapshot.sources.append(contentsOf: result.sources)
                }
            }
            if let enricher = plugin as? any SessionEnricherPlugin, enabled {
                try enricher.enrich(
                    sessions: &snapshot.sessions,
                    sources: &snapshot.sources,
                    openMappings: preferences.openMappings,
                    context: context,
                    validateURL: { raw in
                        self.validateURL(raw, config: config, enforceContext: true)
                    })
            }
            snapshot.sessions.sort(by: SessionRecord.aiReplyOrder)
            snapshot.allowedOpenSchemes = pluginRegistry.allowedOpenSchemes(config: config)
            let changed = snapshot.sessions != previousSessions || snapshot.sources != previousSources
            if changed { snapshot.updatedAt = Date() }
            diagnostics.durationMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
            snapshot.scan = diagnostics
            if changed { try save(snapshot, name: "index.json") }
            snapshot.scan?.durationMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
            decodedFiles["index.json"]?.value = snapshot
            return snapshot
        }
        if needsFullRefresh { return try refresh() }
        return try updated ?? refresh()
    }

    public func snapshot() throws -> IndexSnapshot {
        let existing: IndexSnapshot? = try withStoreLock {
            guard var snapshot = try load(IndexSnapshot.self, name: "index.json") else { return nil }
            let preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            let config = try pluginConfigStore.load()
            var needsSanitizedSave = false

            let allSourcePlugins = pluginRegistry.allSessionSourcePlugins(
                config: config, host: pluginHost)

            // Drop cached sessions from explicitly disabled plugins that don't retain disabled data.
            for plugin in allSourcePlugins where !config.isPluginEnabled(plugin.manifest) {
                let before = snapshot.sessions.count
                snapshot.sessions.removeAll { plugin.owns(session: $0) }
                if snapshot.sessions.count != before { needsSanitizedSave = true }
            }

            for index in snapshot.sessions.indices {
                let id = snapshot.sessions[index].id
                let beforeSession = snapshot.sessions[index]
                snapshot.sessions[index].isFavorite = preferences.favorites.contains(id)
                snapshot.sessions[index].isCompleted = preferences.completed.contains(id)

                if let owner = allSourcePlugins.first(where: { $0.owns(session: snapshot.sessions[index]) }) {
                    let ctx = makePluginContext(for: owner.manifest, pluginConfig: config)
                    owner.sanitizeCachedSession(&snapshot.sessions[index], context: ctx)
                    if let explicit = preferences.openMappings[id],
                        let validated = validateURL(explicit, config: config, enforceContext: true)
                    {
                        snapshot.sessions[index].openURL = validated
                        snapshot.sessions[index].openUnavailableReason = nil
                    } else {
                        let resolved = owner.resolveOpenURL(
                            for: snapshot.sessions[index],
                            explicitMapping: preferences.openMappings[id],
                            context: ctx)
                        snapshot.sessions[index].openURL = resolved.url
                        if resolved.url != nil {
                            snapshot.sessions[index].openUnavailableReason = nil
                        } else if let reason = resolved.unavailableReason {
                            snapshot.sessions[index].openUnavailableReason = reason
                        }
                    }
                } else if let explicit = preferences.openMappings[id],
                    let validated = validateURL(explicit, config: config, enforceContext: true)
                {
                    snapshot.sessions[index].openURL = validated
                    snapshot.sessions[index].openUnavailableReason = nil
                } else if let existingURL = snapshot.sessions[index].openURL {
                    snapshot.sessions[index].openURL = validateURL(
                        existingURL, config: config, enforceContext: true)
                }

                if snapshot.sessions[index].openURL != nil {
                    snapshot.sessions[index].openUnavailableReason = nil
                } else if snapshot.sessions[index].openUnavailableReason == nil {
                    snapshot.sessions[index].openUnavailableReason = "尚无已核验的来源链接，可显式配置映射"
                }

                if snapshot.sessions[index].title != beforeSession.title
                    || snapshot.sessions[index].source != beforeSession.source
                    || snapshot.sessions[index].openURL != beforeSession.openURL
                {
                    needsSanitizedSave = true
                }
            }
            snapshot.usage = cachedUsage()
            snapshot.allowedOpenSchemes = pluginRegistry.allowedOpenSchemes(config: config)
            if needsSanitizedSave { try save(snapshot, name: "index.json") }
            return snapshot
        }
        return try existing ?? refresh()
    }

    public func filteredSessions(
        query: String = "", favoritesOnly: Bool = false, includeCompleted: Bool = false
    ) throws -> [SessionRecord] {
        try snapshot().filteredSessions(
            query: query, favoritesOnly: favoritesOnly, includeCompleted: includeCompleted)
    }

    public func cachedSnapshot() -> IndexSnapshot? {
        try? withStoreLock {
            guard var snapshot = try load(IndexSnapshot.self, name: "index.json") else { return nil }
            snapshot.usage = try loadUsageFile() ?? snapshot.usage
            return snapshot
        }
    }

    // MARK: - Favorites, Completion, Open Mappings

    public func setFavorite(id: String, value: Bool) throws {
        try withStoreLock {
            guard let snapshot = try load(IndexSnapshot.self, name: "index.json"),
                snapshot.sessions.contains(where: { $0.id == id })
            else { throw HuantaiError.sessionNotFound }
            var preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            if value { preferences.favorites.insert(id) } else { preferences.favorites.remove(id) }
            try save(preferences, name: "preferences.json")
        }
    }

    public func setCompleted(id: String, value: Bool) throws {
        try withStoreLock {
            guard let snapshot = try load(IndexSnapshot.self, name: "index.json"),
                snapshot.sessions.contains(where: { $0.id == id })
            else { throw HuantaiError.sessionNotFound }
            var preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            if value { preferences.completed.insert(id) } else { preferences.completed.remove(id) }
            try save(preferences, name: "preferences.json")
        }
    }

    public func setOpenMapping(id: String, url: String) throws {
        let config = try pluginConfig()
        guard let structurallyValid = validateURL(url, config: config, enforceContext: false) else {
            throw HuantaiError.invalidOpenURL
        }
        try withStoreLock {
            guard let snapshot = try load(IndexSnapshot.self, name: "index.json"),
                snapshot.sessions.contains(where: { $0.id == id })
            else { throw HuantaiError.sessionNotFound }
            guard let validated = validateURL(structurallyValid, config: config, enforceContext: true) else {
                throw HuantaiError.invalidConfiguration("会话链接的数据目录必须匹配对应插件的来源设置。")
            }
            var preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            preferences.openMappings[id] = validated
            try save(preferences, name: "preferences.json")
        }
    }

    // MARK: - Quota / Usage (100% Plugin-Driven)

    public func cachedUsage() -> UsageSummary {
        (try? withUsageLock { try loadUsageFile() }) ?? UsageSummary()
    }

    @discardableResult
    public func importUsageSnapshot(from url: URL, pluginID: String? = nil) throws -> UsageSummary {
        let size = try fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        guard let size, size.intValue <= 2 * 1024 * 1024 else { throw HuantaiError.invalidUsageSnapshot }
        let data = try Data(contentsOf: url)
        let config = try pluginConfig()
        let quotaPlugins = pluginRegistry.activeQuotaPlugins(config: config, host: pluginHost)
        let candidates =
            pluginID.map { id in quotaPlugins.filter { $0.manifest.id == id } } ?? quotaPlugins
        var imported: QuotaProviderSnapshot?
        for plugin in candidates {
            if let snap = try? plugin.importOfflineSnapshot(from: data, importedAt: Date()) {
                imported = snap
                break
            }
        }
        guard let snapshot = imported else { throw HuantaiError.invalidUsageSnapshot }
        return try withUsageLock {
            var usage = try loadUsageFile() ?? UsageSummary()
            if let idx = usage.providers.firstIndex(where: { $0.pluginID == snapshot.pluginID }) {
                usage.providers[idx] = snapshot
            } else {
                usage.providers.insert(snapshot, at: 0)
            }
            try saveUsageFile(usage)
            return usage
        }
    }

    /// Refreshes all active `QuotaProviderPlugin`s (built-in & external JS/TS Token Plans) in parallel.
    @discardableResult
    public func refreshUsage() throws -> UsageSummary {
        let config = try pluginConfig()
        let quotaPlugins = pluginRegistry.activeQuotaPlugins(config: config, host: pluginHost)

        let group = DispatchGroup()
        let lock = NSLock()
        var results: [String: Result<QuotaProviderSnapshot, Error>] = [:]

        for plugin in quotaPlugins {
            let context = makePluginContext(for: plugin.manifest, pluginConfig: config)
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let outcome = Result { try plugin.fetchQuota(context: context) }
                lock.lock()
                results[plugin.manifest.id] = outcome
                lock.unlock()
                group.leave()
            }
        }
        group.wait()

        return try withUsageLock {
            let previous = try loadUsageFile() ?? UsageSummary()
            var nextProviders: [QuotaProviderSnapshot] = []
            var firstError: Error?
            var succeededCount = 0

            for plugin in quotaPlugins {
                let id = plugin.manifest.id
                let prior = previous.provider(id: id)
                switch results[id] {
                case .success(var snap):
                    snap.recordOpeningBalances(from: prior)
                    nextProviders.append(snap)
                    succeededCount += 1
                case .failure(let error):
                    if firstError == nil { firstError = error }
                    var fallback =
                        prior
                        ?? QuotaProviderSnapshot(
                            pluginID: id, name: plugin.manifest.name, tracks: [],
                            observedAt: nil, status: "", source: nil)
                    fallback.refreshFailed = true
                    fallback.status =
                        fallback.observedAt == nil
                        ? "\(plugin.manifest.name) 额度读取失败：" + error.localizedDescription
                        : "\(plugin.manifest.name) 额度刷新失败，显示上次读取：" + error.localizedDescription
                    nextProviders.append(fallback)
                case .none:
                    break
                }
            }

            let merged = UsageSummary(providers: nextProviders)
            try saveUsageFile(merged)

            if !quotaPlugins.isEmpty && succeededCount == 0, let firstError {
                throw firstError
            }
            return merged
        }
    }

    // MARK: - Open URL Validation & Opening

    public static func validatedOpenURL(_ string: String) -> String? {
        PluginRegistry.makeDefault().validateOpenURL(string, config: PluginConfigFile(), context: nil)
    }

    public func validatedOpenURL(_ string: String, enforceContext: Bool = false) -> String? {
        let config = (try? pluginConfigStore.load()) ?? PluginConfigFile()
        return validateURL(string, config: config, enforceContext: enforceContext)
    }

    private func validateURL(
        _ string: String, config: PluginConfigFile, enforceContext: Bool
    ) -> String? {
        for plugin in pluginRegistry.allPlugins(config: config, host: pluginHost) {
            let ctx = enforceContext ? makePluginContext(for: plugin.manifest, pluginConfig: config) : nil
            if let source = plugin as? any SessionSourcePlugin,
                let valid = source.validateOpenURL(string, context: ctx)
            {
                return valid
            }
            if let enricher = plugin as? any SessionEnricherPlugin,
                let valid = enricher.validateOpenURL(string, context: ctx)
            {
                return valid
            }
        }
        return nil
    }

    public func openSessionURL(_ url: URL, completion: @escaping @Sendable (Error?) -> Void) {
        let config = (try? pluginConfigStore.load()) ?? PluginConfigFile()
        let scheme = url.scheme?.lowercased() ?? ""
        for plugin in pluginRegistry.allPlugins(config: config, host: pluginHost) {
            guard plugin.manifest.openSchemes.contains(scheme) else { continue }
            let ctx = makePluginContext(for: plugin.manifest, pluginConfig: config)
            if let source = plugin as? any SessionSourcePlugin,
                source.validateOpenURL(url.absoluteString, context: nil) != nil
            {
                source.openSessionURL(url, context: ctx, completion: completion)
                return
            }
            if let enricher = plugin as? any SessionEnricherPlugin,
                enricher.validateOpenURL(url.absoluteString, context: nil) != nil
            {
                enricher.openSessionURL(url, context: ctx, completion: completion)
                return
            }
        }
        completion(HuantaiError.invalidOpenURL)
    }

    // MARK: - Persistence & Locking

    private struct Preferences: Codable {
        var favorites: Set<String> = []
        var openMappings: [String: String] = [:]
        var completed: Set<String> = []

        init() {}
        private enum CodingKeys: String, CodingKey { case favorites, openMappings, completed }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            favorites = try values.decodeIfPresent(Set<String>.self, forKey: .favorites) ?? []
            openMappings = try values.decodeIfPresent([String: String].self, forKey: .openMappings) ?? [:]
            completed = try values.decodeIfPresent(Set<String>.self, forKey: .completed) ?? []
        }
    }

    private func withStoreLock<T>(_ action: () throws -> T) throws -> T {
        mutex.lock()
        defer { mutex.unlock() }
        try fileManager.createDirectory(
            at: dataDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let lockPath = dataDirectory.appendingPathComponent("store.lock").path
        let descriptor = Darwin.open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw HuantaiError.sourceUnavailable("无法写入换台本地索引目录") }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw HuantaiError.sourceUnavailable("无法锁定换台本地索引") }
        defer { flock(descriptor, LOCK_UN) }
        return try action()
    }

    private func withUsageLock<T>(_ action: () throws -> T) throws -> T {
        usageMutex.lock()
        defer { usageMutex.unlock() }
        try fileManager.createDirectory(
            at: dataDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let lockPath = dataDirectory.appendingPathComponent("usage.lock").path
        let descriptor = Darwin.open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw HuantaiError.sourceUnavailable("无法写入换台本地索引目录") }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw HuantaiError.sourceUnavailable("无法锁定换台额度缓存") }
        defer { flock(descriptor, LOCK_UN) }
        return try action()
    }

    private func loadUsageFile() throws -> UsageSummary? {
        let url = dataDirectory.appendingPathComponent("usage.json")
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try HuantaiJSON.decoder().decode(UsageSummary.self, from: Data(contentsOf: url))
    }

    private func saveUsageFile(_ value: UsageSummary) throws {
        let url = dataDirectory.appendingPathComponent("usage.json")
        try HuantaiJSON.encoder().encode(value).write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func load<T: Decodable>(_ type: T.Type, name: String) throws -> T? {
        let url = dataDirectory.appendingPathComponent(name)
        guard fileManager.fileExists(atPath: url.path) else {
            decodedFiles[name] = nil
            return nil
        }
        let stamp = try FileStamp(url: url)
        if let cached = decodedFiles[name], cached.stamp == stamp, let value = cached.value as? T {
            return value
        }
        let decoder = HuantaiJSON.decoder()
        let value = try decoder.decode(type, from: Data(contentsOf: url))
        decodedFiles[name] = (stamp, value)
        return value
    }

    private func save<T: Encodable>(_ value: T, name: String) throws {
        let encoder = HuantaiJSON.encoder()
        let url = dataDirectory.appendingPathComponent(name)
        try encoder.encode(value).write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        decodedFiles[name] = (try FileStamp(url: url), value)
    }

    private struct FileStamp: Equatable {
        var size: UInt64
        var modified: Date?
        var fileNumber: UInt64?
        init(url: URL) throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            modified = attributes[.modificationDate] as? Date
            fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        }
    }
}

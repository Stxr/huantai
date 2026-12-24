import CSQLite
import Darwin
import Foundation

public final class SessionStore: @unchecked Sendable {
    public let dataDirectory: URL
    public let codexDirectory: URL
    public let botmuxDirectory: URL
    public let deepSeekHarnessDirectory: URL
    public let orcaDirectory: URL
    private let deepSeekHarnessScanner = DeepSeekHarnessScanner()
    private let orcaScanner = OrcaScanner()
    private let tokenUsageScanner = SessionTokenUsageScanner()
    var remoteScanner = RemoteCodexScanner()
    private let botmuxTopics: BotmuxTopics
    private let mutex = NSLock()
    private let usageMutex = NSLock()
    private let fileManager = FileManager.default
    private var decodedFiles: [String: (stamp: FileStamp, value: Any)] = [:]
    private var cachedLocalMetadata: (stamp: LocalMetadataStamp, threads: [ThreadMetadata])?

    public init(
        dataDirectory: URL? = nil, codexDirectory: URL? = nil, botmuxDirectory: URL? = nil,
        deepSeekHarnessDirectory: URL? = nil, orcaDirectory: URL? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configuredHome = ProcessInfo.processInfo.environment["HUANTAI_HOME"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        self.dataDirectory =
            dataDirectory ?? configuredHome
            ?? home
            .appendingPathComponent("Library/Application Support/huantai", isDirectory: true)
        self.codexDirectory =
            codexDirectory ?? ProcessInfo.processInfo.environment["HUANTAI_CODEX_HOME"].map {
                URL(fileURLWithPath: $0, isDirectory: true)
            } ?? home.appendingPathComponent(".codex", isDirectory: true)
        self.botmuxDirectory =
            botmuxDirectory ?? ProcessInfo.processInfo.environment["HUANTAI_BOTMUX_HOME"].map {
                URL(fileURLWithPath: $0, isDirectory: true)
            } ?? home.appendingPathComponent(".botmux/data/session-stores", isDirectory: true)
        self.deepSeekHarnessDirectory =
            deepSeekHarnessDirectory
            ?? (ProcessInfo.processInfo.environment["HUANTAI_DSH_HOME"]
            ?? ProcessInfo.processInfo.environment["DSH_HOME"]).map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
            } ?? home.appendingPathComponent(".dsh", isDirectory: true)
        self.orcaDirectory =
            orcaDirectory
            ?? ProcessInfo.processInfo.environment["HUANTAI_ORCA_HOME"].map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
            } ?? home.appendingPathComponent("Library/Application Support/orca", isDirectory: true)
        botmuxTopics = BotmuxTopics(directory: self.dataDirectory)
        remoteScanner = RemoteCodexScanner { [topics = botmuxTopics] target in
            try RemoteCodexReader.read(target, topics: topics)
        }
    }

    /// CLI callers can wait for remote reads without holding the store lock.
    public func refreshRemotes() throws -> IndexSnapshot {
        let targets = try configuration().remoteTargets
        let previous = try snapshot().sessions
        for target in targets {
            _ = remoteScanner.scan(
                target,
                cached: previous.filter {
                    $0.id.hasPrefix(RemoteCodexReader.prefix(target))
                }, wait: true)
        }
        return try refresh()
    }

    /// Fast path triggered by Orca file/hook events: updates only Orca sessions and Codex-in-Orca routing.
    public func refreshOrcaOnly() throws -> IndexSnapshot {
        let started = ProcessInfo.processInfo.systemUptime
        var needsFullRefresh = false
        let updated: IndexSnapshot? = try withStoreLock {
            let configuration = try load(StoreConfiguration.self, name: "config.json") ?? StoreConfiguration()
            guard configuration.orcaEnabled, var snapshot = try load(IndexSnapshot.self, name: "index.json")
            else {
                needsFullRefresh = true
                return nil
            }
            let previousSessions = snapshot.sessions
            let previousSources = snapshot.sources
            let preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            var diagnostics = ScanDiagnostics()
            let root = orcaRoot(configuration)
            let result = try orcaScanner.scan(home: root, diagnostics: &diagnostics)
            var mergedOrcaIDs = Set<String>()
            for index in snapshot.sessions.indices
            where !snapshot.sessions[index].id.hasPrefix("remote:")
                && !snapshot.sessions[index].id.hasPrefix("orca:")
                && snapshot.sessions[index].source != "DeepSeek Harness"
                && snapshot.sessions[index].source != "Botmux"
            {
                let id = snapshot.sessions[index].id
                if let assoc = result.codexAssociations[id] {
                    snapshot.sessions[index].source = "Orca"
                    snapshot.sessions[index].openURL =
                        preferences.openMappings[id]
                        .flatMap { validatedMapping($0, configuration: configuration) }
                        ?? assoc.openURL
                    snapshot.sessions[index].openUnavailableReason = nil
                    if let replyAt = assoc.lastAIReplyAt,
                        snapshot.sessions[index].lastAIReplyAt.map({ replyAt > $0 }) ?? true
                    {
                        snapshot.sessions[index].lastAIReplyAt = replyAt
                        if let preview = assoc.lastAIReplyPreview {
                            snapshot.sessions[index].lastAIReplyPreview = preview
                        }
                    }
                    if snapshot.sessions[index].title.hasPrefix("未命名会话"), let title = assoc.title {
                        snapshot.sessions[index].title = title
                    }
                    if snapshot.sessions[index].cwd.isEmpty, let cwd = assoc.cwd {
                        snapshot.sessions[index].cwd = cwd
                    }
                    mergedOrcaIDs.insert("orca:" + assoc.orcaSessionID)
                } else if snapshot.sessions[index].source == "Orca" {
                    // Tab was closed in Orca; revert local Codex thread back to Codex routing.
                    snapshot.sessions[index].source = "Codex"
                    snapshot.sessions[index].openURL =
                        preferences.openMappings[id]
                        .flatMap { validatedMapping($0, configuration: configuration) }
                        ?? SourceOpening.codexURL(sessionID: id)
                    snapshot.sessions[index].openUnavailableReason =
                        snapshot.sessions[index].openURL == nil
                        ? "尚无已核验的来源链接，可显式配置映射" : nil
                }
            }
            snapshot.sessions.removeAll { $0.id.hasPrefix("orca:") }
            for var session in result.sessions where !mergedOrcaIDs.contains(session.id) {
                session.isFavorite = preferences.favorites.contains(session.id)
                session.isCompleted = preferences.completed.contains(session.id)
                session.openURL = orcaOpenURL(
                    for: session, mapping: preferences.openMappings[session.id],
                    configuration: configuration)
                session.openUnavailableReason = nil
                snapshot.sessions.append(session)
            }
            snapshot.sessions.sort(by: SessionRecord.aiReplyOrder)
            let bridgeSuffix = result.bridgeReady ? " · 桥接已就绪" : " · CLI 回退"
            let detail =
                result.unreadable == 0
                ? "已连接（只读）；\(result.sessions.count) 个会话" + bridgeSuffix
                : "已读取 \(result.sessions.count) 个会话；\(result.unreadable) 个记录不可读" + bridgeSuffix
            let status = SourceStatus(id: "orca", name: "本机 Orca", status: detail)
            if let sourceIndex = snapshot.sources.firstIndex(where: { $0.id == "orca" }) {
                snapshot.sources[sourceIndex] = status
            } else {
                snapshot.sources.append(status)
            }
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

    public func refresh() throws -> IndexSnapshot {
        let started = ProcessInfo.processInfo.systemUptime
        return try withStoreLock {
            let preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            let configuration = try load(StoreConfiguration.self, name: "config.json") ?? StoreConfiguration()
            let cached = try load(ScanCache.self, name: "reply-cache.json") ?? ScanCache()
            var nextCache = ScanCache()
            var sources: [SourceStatus] = []
            var sessions: [SessionRecord] = []
            var snapshotDate = Date()
            var metadataFresh = false
            var diagnostics = ScanDiagnostics()
            let codexRoot =
                configuration.codexHome.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? codexDirectory
            let resolvedCodexRoot = codexRoot.resolvingSymlinksInPath().standardizedFileURL
            let allowedPrefixes = ["sessions", "archived_sessions"].map {
                resolvedCodexRoot.appendingPathComponent($0, isDirectory: true).standardizedFileURL.path + "/"
            }
            if configuration.codexEnabled {
                do {
                    let metadata = try readLocalMetadata(in: codexRoot)
                    metadataFresh = true
                    var unavailableRollouts = 0
                    for thread in metadata {
                        let allowed = safeRolloutURL(
                            path: thread.rolloutPath, allowedPrefixes: allowedPrefixes)
                        var reply: Date?
                        var preview: String?
                        if let allowed {
                            do {
                                let attributes = try fileManager.attributesOfItem(atPath: allowed.path)
                                let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
                                let modified =
                                    (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                                let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
                                var readOffset: UInt64
                                if let old = cached.entries[thread.id], old.path == allowed.path,
                                    cached.version == ScanCache.currentVersion,
                                    old.size == size, old.modified == modified, old.fileNumber == fileNumber,
                                    let offset = old.readOffset
                                {
                                    reply = old.lastAIReplyAt
                                    preview = old.preview
                                    readOffset = offset
                                    diagnostics.unchangedFiles += 1
                                } else {
                                    let old = cached.entries[thread.id]
                                    let appendOnly =
                                        cached.version == ScanCache.currentVersion
                                        && old?.path == allowed.path
                                        && fileNumber != nil && old?.fileNumber == fileNumber
                                        && (old?.size ?? UInt64.max) < size
                                        && old?.readOffset != nil
                                        && (old?.readOffset ?? UInt64.max) <= (old?.size ?? 0)
                                    let result = try RolloutReplyScanner.scan(
                                        in: allowed, startingAt: appendOnly ? old!.readOffset! : 0,
                                        previousReply: appendOnly ? old?.lastAIReplyAt : nil,
                                        previousPreview: appendOnly ? old?.preview : nil, limit: size)
                                    reply = result.lastAIReplyAt
                                    preview = result.preview
                                    readOffset = result.committedOffset
                                    diagnostics.bytesRead += result.bytesRead
                                    if appendOnly {
                                        diagnostics.appendedFiles += 1
                                    } else {
                                        diagnostics.fullReadFiles += 1
                                    }
                                }
                                nextCache.entries[thread.id] = ScanEntry(
                                    path: allowed.path, size: size,
                                    modified: modified, lastAIReplyAt: reply, preview: preview,
                                    readOffset: readOffset,
                                    fileNumber: fileNumber)
                            } catch { unavailableRollouts += 1 }
                        } else {
                            unavailableRollouts += 1
                        }
                        let mapping =
                            preferences.openMappings[thread.id].flatMap {
                                validatedMapping($0, configuration: configuration)
                            }
                            ?? SourceOpening.codexURL(sessionID: thread.id)
                        sessions.append(
                            SessionRecord(
                                id: thread.id,
                                title: displayTitle(thread.title, id: thread.id),
                                cwd: cleanMetadata(thread.cwd), source: sourceName(thread.source),
                                machine: "本机",
                                lastAIReplyAt: reply, lastAIReplyPreview: preview,
                                isFavorite: preferences.favorites.contains(thread.id),
                                openURL: mapping,
                                openUnavailableReason: mapping == nil ? "尚无已核验的来源链接，可显式配置映射" : nil,
                                tokenUsage: allowed.flatMap { tokenUsageScanner.scan($0) }))
                    }
                    let detail =
                        unavailableRollouts == 0
                        ? "已连接（只读）" : "已连接（只读）；\(unavailableRollouts) 个回复记录不可读或不在允许目录"
                    sources.append(SourceStatus(id: "local", name: "本机 Codex", status: detail))
                } catch {
                    if let previous = try load(IndexSnapshot.self, name: "index.json"),
                        !previous.sessions.isEmpty
                    {
                        sessions = previous.sessions.filter {
                            $0.source != "DeepSeek Harness" && $0.source != "Orca"
                                && !$0.id.hasPrefix("remote:")
                        }
                        snapshotDate = previous.updatedAt
                        nextCache = cached
                        sources.append(
                            SourceStatus(
                                id: "local", name: "本机 Codex",
                                status: "索引暂不可读；显示上次缓存（"
                                    + ISO8601DateFormatter().string(from: previous.updatedAt)
                                    + "）"))
                    } else {
                        sources.append(
                            SourceStatus(id: "local", name: "本机 Codex", status: "未连接：本地会话索引不存在或不可读"))
                    }
                }
            } else {
                sources.append(SourceStatus(id: "local", name: "本机 Codex", status: "已关闭"))
            }
            let botmux = readBotmuxAssociations()
            if botmux.databaseCount > 0 {
                for index in sessions.indices where botmux.sessionIDs.contains(sessions[index].id) {
                    sessions[index].source = "Botmux"
                    if let title = botmux.titles[sessions[index].id] { sessions[index].title = title }
                    sessions[index].openURL =
                        preferences.openMappings[sessions[index].id]
                        .flatMap { validatedMapping($0, configuration: configuration) }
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
                        id: "botmux", name: "本机 Botmux",
                        status: "已关联 \(sessions.filter { $0.source == "Botmux" }.count) 个 Codex 会话（只读）"))
            }
            if configuration.deepSeekHarnessEnabled {
                let root =
                    configuration.deepSeekHarnessHome.map { URL(fileURLWithPath: $0, isDirectory: true) }
                    ?? deepSeekHarnessDirectory
                do {
                    let result = try deepSeekHarnessScanner.scan(home: root, diagnostics: &diagnostics)
                    sessions.append(contentsOf: result.sessions)
                    metadataFresh = true
                    let detail =
                        result.unreadable == 0
                        ? "已连接（只读）；\(result.sessions.count) 个会话"
                        : "已读取 \(result.sessions.count) 个会话；\(result.unreadable) 个记录格式不支持或不可读"
                    sources.append(
                        SourceStatus(id: "deepseek-harness", name: "本机 DeepSeek Harness", status: detail))
                } catch {
                    let previous =
                        (try? load(IndexSnapshot.self, name: "index.json"))?.sessions.filter {
                            $0.source == "DeepSeek Harness"
                        } ?? []
                    sessions.append(contentsOf: previous)
                    let detail = previous.isEmpty ? "未连接：会话目录不存在或不可读" : "会话目录暂不可读；显示上次缓存"
                    sources.append(
                        SourceStatus(id: "deepseek-harness", name: "本机 DeepSeek Harness", status: detail))
                }
            } else {
                sources.append(
                    SourceStatus(id: "deepseek-harness", name: "本机 DeepSeek Harness", status: "已关闭"))
            }
            if configuration.orcaEnabled {
                let root = orcaRoot(configuration)
                do {
                    let result = try orcaScanner.scan(home: root, diagnostics: &diagnostics)
                    var mergedOrcaIDs = Set<String>()
                    // When a local Codex session is also hosted by Orca, prefer jumping into Orca.
                    for index in sessions.indices
                    where !sessions[index].id.hasPrefix("remote:")
                        && sessions[index].source != "DeepSeek Harness"
                        && sessions[index].source != "Botmux"
                    {
                        guard let assoc = result.codexAssociations[sessions[index].id] else { continue }
                        sessions[index].source = "Orca"
                        sessions[index].openURL =
                            preferences.openMappings[sessions[index].id]
                            .flatMap { validatedMapping($0, configuration: configuration) }
                            ?? assoc.openURL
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
                    }
                    sessions.append(contentsOf: result.sessions.filter { !mergedOrcaIDs.contains($0.id) })
                    metadataFresh = true
                    let bridgeSuffix = result.bridgeReady ? " · 桥接已就绪" : " · CLI 回退"
                    let detail =
                        result.unreadable == 0
                        ? "已连接（只读）；\(result.sessions.count) 个会话" + bridgeSuffix
                        : "已读取 \(result.sessions.count) 个会话；\(result.unreadable) 个记录不可读" + bridgeSuffix
                    sources.append(SourceStatus(id: "orca", name: "本机 Orca", status: detail))
                } catch {
                    let previous =
                        (try? load(IndexSnapshot.self, name: "index.json"))?.sessions.filter {
                            $0.source == "Orca" && $0.id.hasPrefix("orca:")
                        } ?? []
                    sessions.append(contentsOf: previous)
                    let detail = previous.isEmpty ? "未连接：Orca 会话库不存在或不可读" : "Orca 会话库暂不可读；显示上次缓存"
                    sources.append(SourceStatus(id: "orca", name: "本机 Orca", status: detail))
                }
            } else {
                sources.append(SourceStatus(id: "orca", name: "本机 Orca", status: "已关闭"))
            }
            let previousRemoteSessions = (try? load(IndexSnapshot.self, name: "index.json"))?.sessions ?? []
            for target in configuration.remoteTargets {
                let result = remoteScanner.scan(
                    target,
                    cached: previousRemoteSessions.filter {
                        $0.id.hasPrefix(RemoteCodexReader.prefix(target))
                    })
                sessions.append(
                    contentsOf: result.sessions.map { session in
                        var value = session
                        value.title = displayTitle(value.title, id: value.id)
                        value.cwd = cleanMetadata(value.cwd)
                        return value
                    })
                sources.append(
                    SourceStatus(id: "remote-" + target.id, name: target.name, status: result.status))
            }
            for index in sessions.indices {
                sessions[index].isFavorite = preferences.favorites.contains(sessions[index].id)
                sessions[index].isCompleted = preferences.completed.contains(sessions[index].id)
                if sessions[index].source == "DeepSeek Harness" {
                    sessions[index].openURL = deepSeekHarnessOpenURL(
                        for: sessions[index], mapping: preferences.openMappings[sessions[index].id],
                        configuration: configuration)
                    sessions[index].openUnavailableReason = nil
                } else if sessions[index].source == "Orca" {
                    sessions[index].openURL = orcaOpenURL(
                        for: sessions[index], mapping: preferences.openMappings[sessions[index].id],
                        configuration: configuration)
                    sessions[index].openUnavailableReason = nil
                } else if sessions[index].id.hasPrefix("remote:") {
                    sessions[index].openURL =
                        preferences.openMappings[sessions[index].id].flatMap {
                            validatedMapping($0, configuration: configuration)
                        }
                        ?? sessions[index].openURL.flatMap {
                            validatedMapping($0, configuration: configuration)
                        }
                    if sessions[index].openURL != nil { sessions[index].openUnavailableReason = nil }
                } else if sessions[index].source != "Botmux" {
                    sessions[index].openURL =
                        preferences.openMappings[sessions[index].id]
                        .flatMap { validatedMapping($0, configuration: configuration) }
                        ?? SourceOpening.codexURL(sessionID: sessions[index].id)
                    sessions[index].openUnavailableReason =
                        sessions[index].openURL == nil
                        ? "尚无已核验的来源链接，可显式配置映射" : nil
                }
            }
            let usage = cachedUsage()
            if nextCache != cached { try save(nextCache, name: "reply-cache.json") }
            let previousSnapshot = try? load(IndexSnapshot.self, name: "index.json")
            let sortedSessions = sessions.sorted(by: SessionRecord.aiReplyOrder)
            let unchanged =
                previousSnapshot.map {
                    $0.sessions == sortedSessions && $0.sources == sources && $0.usage == usage
                } ?? false
            if metadataFresh { snapshotDate = Date() }
            diagnostics.durationMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
            var snapshot = IndexSnapshot(
                sessions: sortedSessions,
                usage: usage, sources: sources,
                updatedAt: unchanged ? previousSnapshot!.updatedAt : snapshotDate,
                scan: diagnostics)
            if !unchanged { try save(snapshot, name: "index.json") }
            // Returned/shared in-process metrics include encoding and persistence as well.
            snapshot.scan?.durationMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
            decodedFiles["index.json"]?.value = snapshot
            return snapshot
        }
    }

    public func snapshot() throws -> IndexSnapshot {
        let existing: IndexSnapshot? = try withStoreLock {
            guard var snapshot = try load(IndexSnapshot.self, name: "index.json") else { return nil }
            let preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            let configuration = try load(StoreConfiguration.self, name: "config.json") ?? StoreConfiguration()
            var needsSanitizedSave = false
            for index in snapshot.sessions.indices {
                if let target = configuration.remoteTargets.first(where: {
                    snapshot.sessions[index].id.hasPrefix(RemoteCodexReader.prefix($0))
                }) {
                    snapshot.sessions[index] = RemoteCodexReader.applyingBotmuxPreference(
                        snapshot.sessions[index], target: target)
                }
                let title = displayTitle(snapshot.sessions[index].title, id: snapshot.sessions[index].id)
                let source = sourceName(snapshot.sessions[index].source)
                if title != snapshot.sessions[index].title || source != snapshot.sessions[index].source {
                    snapshot.sessions[index].title = title
                    snapshot.sessions[index].source = source
                    needsSanitizedSave = true
                }
                snapshot.sessions[index].isFavorite = preferences.favorites.contains(
                    snapshot.sessions[index].id)
                snapshot.sessions[index].isCompleted = preferences.completed.contains(
                    snapshot.sessions[index].id)
                let previousOpenURL = snapshot.sessions[index].openURL
                if snapshot.sessions[index].source == "DeepSeek Harness" {
                    snapshot.sessions[index].openURL = deepSeekHarnessOpenURL(
                        for: snapshot.sessions[index],
                        mapping: preferences.openMappings[snapshot.sessions[index].id],
                        configuration: configuration)
                } else if snapshot.sessions[index].source == "Orca" {
                    snapshot.sessions[index].openURL = orcaOpenURL(
                        for: snapshot.sessions[index],
                        mapping: preferences.openMappings[snapshot.sessions[index].id],
                        configuration: configuration)
                } else {
                    snapshot.sessions[index].openURL =
                        preferences.openMappings[snapshot.sessions[index].id]
                        .flatMap { validatedMapping($0, configuration: configuration) }
                        ?? (snapshot.sessions[index].source == "Botmux"
                            || snapshot.sessions[index].id.hasPrefix("remote:")
                            ? snapshot.sessions[index].openURL.flatMap {
                                validatedMapping($0, configuration: configuration)
                            }
                            : SourceOpening.codexURL(sessionID: snapshot.sessions[index].id))
                }
                if snapshot.sessions[index].openURL != previousOpenURL { needsSanitizedSave = true }
                if snapshot.sessions[index].openURL != nil {
                    snapshot.sessions[index].openUnavailableReason = nil
                } else if snapshot.sessions[index].openUnavailableReason == nil {
                    snapshot.sessions[index].openUnavailableReason = "尚无已核验的来源链接，可显式配置映射"
                }
            }
            snapshot.usage = cachedUsage()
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

    /// Local task state is independent from source archives, favorites and reply timestamps.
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

    /// Caller must supply an explicitly verified link; this never guesses URLs from session IDs.
    public func setOpenMapping(id: String, url: String) throws {
        guard let validated = Self.validatedOpenURL(url) else { throw HuantaiError.invalidOpenURL }
        try withStoreLock {
            guard let snapshot = try load(IndexSnapshot.self, name: "index.json"),
                snapshot.sessions.contains(where: { $0.id == id })
            else { throw HuantaiError.sessionNotFound }
            let configuration = try load(StoreConfiguration.self, name: "config.json") ?? StoreConfiguration()
            guard validatedMapping(validated, configuration: configuration) != nil else {
                let message =
                    validated.lowercased().hasPrefix("orca://")
                    ? "Orca 会话链接的数据目录必须匹配来源设置。"
                    : "DeepSeek Harness 会话链接的数据目录必须匹配来源设置。"
                throw HuantaiError.invalidConfiguration(message)
            }
            var preferences = try load(Preferences.self, name: "preferences.json") ?? Preferences()
            preferences.openMappings[id] = validated
            try save(preferences, name: "preferences.json")
        }
    }

    public func configuration() throws -> StoreConfiguration {
        try withStoreLock { try load(StoreConfiguration.self, name: "config.json") ?? StoreConfiguration() }
    }

    public func setSessionSource(_ source: SessionSource, enabled: Bool) throws {
        try withStoreLock {
            var configuration = try load(StoreConfiguration.self, name: "config.json") ?? StoreConfiguration()
            switch source {
            case .codex: configuration.codexEnabled = enabled
            case .deepSeekHarness: configuration.deepSeekHarnessEnabled = enabled
            case .orca: configuration.orcaEnabled = enabled
            }
            try save(configuration, name: "config.json")
        }
    }

    public func setSessionDirectory(_ source: SessionSource, path: String?) throws {
        let expanded = path.map {
            ($0.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        }
        if let expanded,
            !expanded.hasPrefix("/")
                || expanded.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        {
            throw HuantaiError.invalidConfiguration("请选择绝对目录路径。")
        }
        try withStoreLock {
            var configuration = try load(StoreConfiguration.self, name: "config.json") ?? StoreConfiguration()
            let previousPath: String?
            switch source {
            case .codex:
                previousPath = configuration.codexHome
                configuration.codexHome = expanded
            case .deepSeekHarness:
                previousPath = configuration.deepSeekHarnessHome
                configuration.deepSeekHarnessHome = expanded
            case .orca:
                previousPath = configuration.orcaHome
                configuration.orcaHome = expanded
            }
            if previousPath != expanded {
                // Cached rows belong to their source root; a new directory must not inherit them on failure.
                if var snapshot = try load(IndexSnapshot.self, name: "index.json") {
                    snapshot.sessions.removeAll { session in
                        switch source {
                        case .deepSeekHarness:
                            return session.source == "DeepSeek Harness"
                        case .orca:
                            return session.source == "Orca" && session.id.hasPrefix("orca:")
                        case .codex:
                            return session.source != "DeepSeek Harness" && !session.id.hasPrefix("orca:")
                                && !session.id.hasPrefix("remote:")
                        }
                    }
                    try save(snapshot, name: "index.json")
                }
                if source == .deepSeekHarness { deepSeekHarnessScanner.reset() }
                if source == .orca { orcaScanner.reset() }
            }
            try save(configuration, name: "config.json")
        }
    }

    public func setRemoteTarget(_ target: RemoteTarget) throws {
        try RemoteCodexReader.validate(target)
        try withStoreLock {
            var configuration = try load(StoreConfiguration.self, name: "config.json") ?? StoreConfiguration()
            let replaced = configuration.remoteTargets.filter { $0.id == target.id }
            configuration.remoteTargets.removeAll {
                $0.id == target.id || RemoteCodexReader.prefix($0) == RemoteCodexReader.prefix(target)
            }
            configuration.remoteTargets.append(target)
            try save(configuration, name: "config.json")
            try removeCachedRemotes(
                replaced.filter {
                    RemoteCodexReader.prefix($0) != RemoteCodexReader.prefix(target)
                })
        }
    }

    public func removeRemoteTarget(id: String) throws {
        try withStoreLock {
            var configuration = try load(StoreConfiguration.self, name: "config.json") ?? StoreConfiguration()
            let removed = configuration.remoteTargets.filter { $0.id == id }
            configuration.remoteTargets.removeAll { $0.id == id }
            try save(configuration, name: "config.json")
            try removeCachedRemotes(removed)
        }
    }

    private func removeCachedRemotes(_ targets: [RemoteTarget]) throws {
        guard !targets.isEmpty, var snapshot = try load(IndexSnapshot.self, name: "index.json") else {
            return
        }
        snapshot.sessions.removeAll { session in
            targets.contains { session.id.hasPrefix(RemoteCodexReader.prefix($0)) }
        }
        snapshot.sources.removeAll { source in targets.contains { source.id == "remote-" + $0.id } }
        try save(snapshot, name: "index.json")
    }

    /// Returns the last persisted index snapshot without triggering a synchronous full scan.
    public func cachedSnapshot() -> IndexSnapshot? {
        try? withStoreLock {
            guard var snapshot = try load(IndexSnapshot.self, name: "index.json") else { return nil }
            snapshot.usage = try loadUsageFile() ?? snapshot.usage
            return snapshot
        }
    }

    public func cachedUsage() -> UsageSummary {
        (try? withUsageLock { try loadUsageFile() }) ?? UsageSummary()
    }

    @discardableResult
    public func importUsageSnapshot(from url: URL) throws -> UsageSummary {
        let size = try fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        guard let size, size.intValue <= 2 * 1024 * 1024 else { throw HuantaiError.invalidUsageSnapshot }
        var summary = try UsageSnapshotImporter.decode(Data(contentsOf: url))
        try withUsageLock {
            let previous = try loadUsageFile()
            summary.agy = previous?.agy
            try saveUsageFile(summary)
        }
        return summary
    }

    @discardableResult
    public func refreshUsage() throws -> UsageSummary {
        try refreshUsage(
            fetchCodex: { try CodexRateLimitsClient().fetch() },
            fetchAgy: { try AgyQuotaClient().fetch() })
    }

    @discardableResult
    public func refreshUsage(
        fetchCodex: @escaping @Sendable () throws -> UsageSummary,
        fetchAgy: @escaping @Sendable () throws -> AgyUsageSummary
    ) throws -> UsageSummary {
        let group = DispatchGroup()
        let resultLock = NSLock()
        var codexResult: Result<UsageSummary, Error> = .failure(CodexRateLimitsError.invalidResponse)
        var agyResult: Result<AgyUsageSummary, Error> = .failure(AgyQuotaError.invalidResponse)

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let outcome = Result { try fetchCodex() }
            resultLock.lock()
            codexResult = outcome
            resultLock.unlock()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let outcome = Result { try fetchAgy() }
            resultLock.lock()
            agyResult = outcome
            resultLock.unlock()
            group.leave()
        }

        group.wait()

        return try withUsageLock {
            let previous = try loadUsageFile() ?? UsageSummary()
            var merged: UsageSummary
            var codexError: Error?
            switch codexResult {
            case .success(let summary):
                merged = summary
                merged.recordCreditsOpening(from: previous)
            case .failure(let error):
                codexError = error
                merged = previous
                if previous.credits != nil { merged.creditsRefreshFailed = true }
                merged.status =
                    previous.observedAt == nil
                    ? "额度读取失败：" + error.localizedDescription
                    : "额度刷新失败，显示上次读取：" + error.localizedDescription
            }

            var agyError: Error?
            switch agyResult {
            case .success(let agySummary):
                merged.agy = agySummary
            case .failure(let error):
                agyError = error
                var fallback = previous.agy ?? AgyUsageSummary()
                fallback.status =
                    fallback.observedAt == nil
                    ? "AGY 额度读取失败：" + error.localizedDescription
                    : "AGY 额度刷新失败，显示上次读取：" + error.localizedDescription
                merged.agy = fallback
            }

            try saveUsageFile(merged)
            if let codexError, agyError != nil {
                throw codexError
            }
            return merged
        }
    }

    public static func validatedOpenURL(_ string: String) -> String? {
        guard string.count <= 4096,
            !string.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            let components = URLComponents(string: string), components.user == nil,
            components.password == nil, components.port == nil,
            let scheme = components.scheme?.lowercased(), let url = components.url
        else { return nil }
        if scheme == "dsh", components.host?.lowercased() == "open",
            ["", "/"].contains(components.path), components.fragment == nil
        {
            if components.query == nil { return SourceOpening.deepSeekHarnessURL }
            return DeepSeekHarnessOpenTarget(url: url)?.urlString
        }
        if scheme == "orca", components.host?.lowercased() == "open",
            ["", "/"].contains(components.path), components.fragment == nil
        {
            if components.query == nil { return SourceOpening.orcaURL }
            return OrcaOpenTarget(url: url)?.urlString
        }
        if scheme == "codex", components.host == "threads",
            components.fragment == nil,
            SourceOpening.codexURL(sessionID: String(components.path.dropFirst())) != nil
        {
            if let items = components.queryItems {
                guard items.count == 1, items[0].name == "hostId",
                    let hostID = items[0].value,
                    hostID.hasPrefix("remote-ssh-discovered:"),
                    let remoteHost = String(hostID.dropFirst("remote-ssh-discovered:".count))
                        .removingPercentEncoding,
                    SourceOpening.codexURL(
                        sessionID: String(components.path.dropFirst()),
                        remoteHost: remoteHost) != nil
                else { return nil }
            }
            return url.absoluteString
        }
        guard ["https", "lark", "x-feishu"].contains(scheme),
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

    private func deepSeekHarnessRoot(_ configuration: StoreConfiguration) -> URL {
        (configuration.deepSeekHarnessHome.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? deepSeekHarnessDirectory).resolvingSymlinksInPath().standardizedFileURL
    }

    private func orcaRoot(_ configuration: StoreConfiguration) -> URL {
        (configuration.orcaHome.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? orcaDirectory).resolvingSymlinksInPath().standardizedFileURL
    }

    private func validatedMapping(_ string: String, configuration: StoreConfiguration) -> String? {
        guard let value = Self.validatedOpenURL(string), let url = URL(string: value) else { return nil }
        if let target = DeepSeekHarnessOpenTarget(url: url),
            target.dataDir != deepSeekHarnessRoot(configuration).path
        {
            return nil
        }
        if let target = OrcaOpenTarget(url: url),
            target.dataDir != orcaRoot(configuration).path
        {
            return nil
        }
        return value
    }

    private func deepSeekHarnessOpenURL(
        for session: SessionRecord, mapping: String?, configuration: StoreConfiguration
    ) -> String? {
        if let mapping, let value = validatedMapping(mapping, configuration: configuration) { return value }
        guard session.id.hasPrefix("dsh:") else { return nil }
        // Derive cached links too: old indexes stored only the application entry, and source settings
        // are authoritative if an index or mapping was copied from another data directory.
        return SourceOpening.deepSeekHarnessURL(
            sessionID: String(session.id.dropFirst(4)), dataDirectory: deepSeekHarnessRoot(configuration))
    }

    private func orcaOpenURL(
        for session: SessionRecord, mapping: String?, configuration: StoreConfiguration
    ) -> String? {
        if let mapping, let value = validatedMapping(mapping, configuration: configuration) { return value }
        if let existing = session.openURL,
            let validated = validatedMapping(existing, configuration: configuration)
        {
            return validated
        }
        return SourceOpening.orcaURL
    }

    private struct ThreadMetadata {
        var id: String
        var title: String
        var cwd: String
        var source: String
        var rolloutPath: String
    }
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
    private struct ScanCache: Codable, Equatable {
        // Recompute replies previously advanced by Botmux silent control markers.
        static let currentVersion = 4
        var version: Int? = currentVersion
        var entries: [String: ScanEntry] = [:]
    }
    private struct ScanEntry: Codable, Equatable {
        var path: String
        var size: UInt64
        var modified: TimeInterval
        var lastAIReplyAt: Date?
        var preview: String?
        var readOffset: UInt64?
        var fileNumber: UInt64?
    }

    private func sourceName(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["cli", "exec", "app", "vscode", "mcp", "codex"].contains(trimmed.lowercased()) {
            return "Codex"
        }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            // Inspect only the top-level tag. Internal parent IDs and source payloads never
            // become display labels or persist in the public index.
            if trimmed.utf8.count <= 16_384,
                let descriptor = try? JSONDecoder().decode(SourceDescriptor.self, from: Data(trimmed.utf8)),
                descriptor.isSubagent
            {
                return "Codex 子会话"
            }
            return "其他来源"
        }
        return trimmed.isEmpty ? "未知来源" : String(cleanMetadata(trimmed).prefix(32))
    }

    private struct SourceDescriptor: Decodable {
        var isSubagent: Bool
        private enum CodingKeys: String, CodingKey { case subagent }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if container.contains(.subagent) {
                isSubagent = !(try container.decodeNil(forKey: .subagent))
            } else {
                isSubagent = false
            }
        }
    }

    /// SQLite title columns may contain transport wrappers or full initial prompts.
    /// Only short display titles enter snapshots; rejected values are never truncated into labels.
    private func validDisplayTitle(_ value: String) -> String? {
        guard value.count <= 160 else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let markers = [
            "<botmux_", "<session_id>", "<user_message>", "<codex_delegation>",
            "# agents.md", "<environment_context>", "<instructions>",
        ]
        let lowercase = trimmed.lowercased()
        guard !markers.contains(where: { lowercase.contains($0) }) else { return nil }
        let cleaned = cleanMetadata(trimmed)
        return cleaned.isEmpty ? nil : cleaned
    }

    private func displayTitle(_ value: String, id: String) -> String {
        validDisplayTitle(value) ?? "未命名会话 · " + String(cleanMetadata(id).prefix(8))
    }

    private func cleanMetadata(_ value: String) -> String {
        String(
            String(
                String.UnicodeScalarView(
                    value.unicodeScalars.filter {
                        !CharacterSet.controlCharacters.contains($0)
                    })
            ).prefix(1000))
    }

    func localSearchFiles(configuration: StoreConfiguration) throws -> [(String, URL?)] {
        try withStoreLock {
            let root = configuration.codexHome.map { URL(fileURLWithPath: $0) } ?? codexDirectory
            let resolved = root.resolvingSymlinksInPath().standardizedFileURL
            let prefixes = ["sessions", "archived_sessions"].map {
                resolved.appendingPathComponent($0).path + "/"
            }
            return try readLocalMetadata(in: root).map {
                ($0.id, safeRolloutURL(path: $0.rolloutPath, allowedPrefixes: prefixes))
            }
        }
    }

    private func safeRolloutURL(path: String, allowedPrefixes: [String]) -> URL? {
        guard !path.isEmpty, path.hasPrefix("/") else { return nil }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        guard resolved.pathExtension == "jsonl",
            allowedPrefixes.contains(where: { resolved.path.hasPrefix($0) })
        else { return nil }
        return resolved
    }

    /// Codex stores generated and renamed display titles separately from the initial prompt.
    /// The index is append-only: later valid entries for a thread replace earlier names.
    private func readCodexDisplayTitles(in root: URL) -> [String: String] {
        let url = root.appendingPathComponent("session_index.jsonl")
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let handle = try? FileHandle(forReadingFrom: url)
        else { return [:] }
        defer { try? handle.close() }
        struct Entry: Decodable {
            let id: String
            let threadName: String
            enum CodingKeys: String, CodingKey {
                case id
                case threadName = "thread_name"
            }
        }
        let decoder = JSONDecoder()
        var titles: [String: String] = [:]
        var pending = Data()
        // Stream bounded lines so an incomplete write or oversized malformed record is harmless.
        var skippingOversizedLine = false
        while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            for byte in chunk {
                if byte == 10 {
                    if !skippingOversizedLine,
                        let entry = try? decoder.decode(Entry.self, from: pending),
                        let title = validDisplayTitle(entry.threadName)
                    {
                        titles[entry.id] = title
                    }
                    pending.removeAll(keepingCapacity: true)
                    skippingOversizedLine = false
                } else if !skippingOversizedLine {
                    if pending.count < 64 * 1024 {
                        pending.append(byte)
                    } else {
                        pending.removeAll(keepingCapacity: true)
                        skippingOversizedLine = true
                    }
                }
            }
        }
        return titles
    }

    private func readLocalMetadata(in root: URL) throws -> [ThreadMetadata] {
        let dbURL = root.appendingPathComponent("state_5.sqlite")
        guard fileManager.fileExists(atPath: dbURL.path),
            (try? dbURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
        else {
            cachedLocalMetadata = nil
            throw HuantaiError.sourceUnavailable("本地 Codex 索引不存在或是软链接")
        }
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let indexURL = root.appendingPathComponent("session_index.jsonl")
        let stamp = (try? FileStamp(url: dbURL)).map { dbStamp in
            LocalMetadataStamp(
                dbPath: dbURL.path,
                db: dbStamp,
                wal: try? FileStamp(url: walURL),
                sessionIndex: try? FileStamp(url: indexURL))
        }
        if let stamp, let cached = cachedLocalMetadata, cached.stamp == stamp {
            return cached.threads
        }
        let query = "SELECT id, title, cwd, source, rollout_path FROM threads"
        let (database, statement) = try openLocalMetadataQuery(dbURL: dbURL, walURL: walURL, query: query)
        defer {
            sqlite3_finalize(statement)
            sqlite3_close(database)
        }
        let displayTitles = readCodexDisplayTitles(in: root)
        var threads: [ThreadMetadata] = []
        func column(_ index: Int32) -> String {
            guard let value = sqlite3_column_text(statement, index) else { return "" }
            return String(cString: value)
        }
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            let id = column(0)
            if !id.isEmpty {
                threads.append(
                    ThreadMetadata(
                        id: id, title: displayTitles[id] ?? displayTitle(column(1), id: id), cwd: column(2),
                        source: sourceName(column(3)), rolloutPath: column(4)))
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw HuantaiError.sourceUnavailable("读取会话元数据失败") }
        if let stamp { cachedLocalMetadata = (stamp, threads) }
        return threads
    }

    private func openLocalMetadataQuery(
        dbURL: URL, walURL: URL, query: String
    ) throws -> (OpaquePointer, OpaquePointer) {
        func openAndPrepare(filename: String, flags: Int32) -> (OpaquePointer, OpaquePointer)? {
            var database: OpaquePointer?
            guard sqlite3_open_v2(filename, &database, flags, nil) == SQLITE_OK, let database else {
                if let database { sqlite3_close(database) }
                return nil
            }
            sqlite3_busy_timeout(database, 2000)
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK, let statement else {
                sqlite3_close(database)
                return nil
            }
            return (database, statement)
        }
        if let opened = openAndPrepare(
            filename: dbURL.path, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX)
        {
            return opened
        }
        // A cleanly closed WAL-mode database without a -wal sidecar fails under plain SQLITE_OPEN_READONLY
        // because SQLite cannot create a -shm file; reading it as immutable avoids both failure and disk writes.
        if !fileManager.fileExists(atPath: walURL.path) {
            var components = URLComponents()
            components.scheme = "file"
            components.path = dbURL.path
            components.queryItems = [URLQueryItem(name: "immutable", value: "1")]
            if let uri = components.string,
                let opened = openAndPrepare(
                    filename: uri, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI)
            {
                return opened
            }
        }
        throw HuantaiError.sourceUnavailable("本地 Codex 索引不可读或元数据格式暂不支持")
    }

    /// Only display and routing metadata is selected; private JSON rows are never loaded.
    private func readBotmuxAssociations() -> (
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
            // json_extract avoids loading or persisting the private JSON row.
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
                            titles[id] = validDisplayTitle(title) ?? validDisplayTitle(nativeTitle)
                        }
                        let scope = sqlite3_column_text(statement, 3).map { String(cString: $0) } ?? ""
                        let chatID = sqlite3_column_text(statement, 4).map { String(cString: $0) } ?? ""
                        var threadID = sqlite3_column_text(statement, 5).map { String(cString: $0) } ?? ""
                        let rootID = sqlite3_column_text(statement, 6).map { String(cString: $0) } ?? ""
                        if scope == "thread", SourceOpening.feishuChatURL(chatID: chatID) != nil,
                            !BotmuxTopics.validTopic(threadID)
                        {
                            threadID = botmuxTopics.topic(root: rootID) ?? threadID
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

    private struct LocalMetadataStamp: Equatable {
        var dbPath: String
        var db: FileStamp
        var wal: FileStamp?
        var sessionIndex: FileStamp?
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

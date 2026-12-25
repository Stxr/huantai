import AppKit
import CSQLite
import Foundation
import HuantaiCore

/// Shared display-title and metadata sanitization utilities for built-in session plugins.
enum BuiltinSessionMetadata {
    static func validDisplayTitle(_ value: String) -> String? {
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

    static func displayTitle(_ value: String, id: String) -> String {
        validDisplayTitle(value) ?? "未命名会话 · " + String(cleanMetadata(id).prefix(8))
    }

    static func cleanMetadata(_ value: String) -> String {
        String(
            String(
                String.UnicodeScalarView(
                    value.unicodeScalars.filter {
                        !CharacterSet.controlCharacters.contains($0)
                    })
            ).prefix(1000))
    }

    static func sourceName(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["cli", "exec", "app", "vscode", "mcp", "codex"].contains(trimmed.lowercased()) {
            return "Codex"
        }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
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
}

/// Built-in session source plugin reading local Codex SQLite metadata and JSONL rollout transcripts.
public final class CodexSessionPlugin: SessionSourcePlugin, @unchecked Sendable {
    public let manifest = PluginManifest(
        id: BuiltinPluginID.codex,
        name: "Codex",
        version: "1.0.0",
        description: "只读索引本机 Codex 会话元数据、最新回复与 Token 用量",
        origin: .builtin,
        capabilities: [.sessionSource],
        openSchemes: ["codex"],
        optionsSchema: [
            PluginOptionField(key: "home", label: "Codex 数据目录", type: .path, description: "默认 ~/.codex")
        ],
        defaultEnabledInEssentials: true,
        defaultEnabledInAll: true,
        symbol: "terminal")

    public let reportsDisabledStatus = true
    public let defaultDirectory: URL?
    private let tokenUsageScanner = SessionTokenUsageScanner()
    private let fileManager = FileManager.default
    private let lock = NSLock()
    private var cachedLocalMetadata: (stamp: LocalMetadataStamp, threads: [ThreadMetadata])?
    private var cachedReplyCache: (stamp: FileStamp, value: ScanCache)?

    public init(defaultDirectory: URL? = nil) {
        self.defaultDirectory = defaultDirectory
    }

    public func scanSessions(
        context: PluginContext,
        previousSessions: [SessionRecord],
        waitForRemote: Bool
    ) throws -> SessionScanResult {
        lock.lock()
        defer { lock.unlock() }

        let codexRoot = resolveRoot(context: context)
        let resolvedCodexRoot = codexRoot.resolvingSymlinksInPath().standardizedFileURL
        let allowedPrefixes = ["sessions", "archived_sessions"].map {
            resolvedCodexRoot.appendingPathComponent($0, isDirectory: true).standardizedFileURL.path + "/"
        }
        let cached = (try? loadReplyCache(in: context.dataDirectory)) ?? ScanCache()
        var nextCache = ScanCache()
        var diagnostics = ScanDiagnostics()
        var sessions: [SessionRecord] = []

        do {
            let metadata = try readLocalMetadata(in: codexRoot)
            var unavailableRollouts = 0
            for thread in metadata {
                let allowed = safeRolloutURL(path: thread.rolloutPath, allowedPrefixes: allowedPrefixes)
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
                            readOffset: readOffset, fileNumber: fileNumber)
                    } catch { unavailableRollouts += 1 }
                } else {
                    unavailableRollouts += 1
                }
                let openURL = SourceOpening.codexURL(sessionID: thread.id)
                sessions.append(
                    SessionRecord(
                        id: thread.id,
                        title: BuiltinSessionMetadata.displayTitle(thread.title, id: thread.id),
                        cwd: BuiltinSessionMetadata.cleanMetadata(thread.cwd),
                        source: BuiltinSessionMetadata.sourceName(thread.source),
                        machine: "本机",
                        lastAIReplyAt: reply,
                        lastAIReplyPreview: preview,
                        openURL: openURL,
                        openUnavailableReason: openURL == nil ? "尚无已核验的来源链接，可显式配置映射" : nil,
                        tokenUsage: allowed.flatMap { tokenUsageScanner.scan($0) }))
            }
            if nextCache != cached {
                try? saveReplyCache(nextCache, in: context.dataDirectory)
            }
            let detail =
                unavailableRollouts == 0
                ? "已连接（只读）" : "已连接（只读）；\(unavailableRollouts) 个回复记录不可读或不在允许目录"
            return SessionScanResult(
                sessions: sessions,
                sources: [SourceStatus(id: "local", name: "本机 Codex", status: detail)],
                metadataFresh: true,
                diagnostics: diagnostics)
        } catch {
            let cachedLocal = previousSessions.filter { owns(session: $0) }
            if !cachedLocal.isEmpty {
                return SessionScanResult(
                    sessions: cachedLocal,
                    sources: [
                        SourceStatus(
                            id: "local", name: "本机 Codex",
                            status: "索引暂不可读；显示上次缓存")
                    ],
                    metadataFresh: false,
                    diagnostics: diagnostics)
            }
            return SessionScanResult(
                sessions: [],
                sources: [SourceStatus(id: "local", name: "本机 Codex", status: "未连接：本地会话索引不存在或不可读")],
                metadataFresh: false,
                diagnostics: diagnostics)
        }
    }

    public func searchSessions(
        query: String,
        context: PluginContext,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> SessionSearchResult {
        lock.lock()
        let codexRoot = resolveRoot(context: context)
        let resolved = codexRoot.resolvingSymlinksInPath().standardizedFileURL
        let prefixes = ["sessions", "archived_sessions"].map {
            resolved.appendingPathComponent($0).path + "/"
        }
        let threads: [ThreadMetadata]
        do {
            threads = try readLocalMetadata(in: codexRoot)
        } catch {
            lock.unlock()
            return SessionSearchResult(warnings: ["本机 Codex 正文搜索失败：\(error.localizedDescription)"])
        }
        lock.unlock()

        var result = SessionSearchResult()
        var unreadable = 0
        for thread in threads {
            if isCancelled() { return result }
            guard let url = safeRolloutURL(path: thread.rolloutPath, allowedPrefixes: prefixes) else {
                unreadable += 1
                continue
            }
            do {
                if try SessionMessageSearch.contains(query, in: url, isCancelled: isCancelled) {
                    result.matchingIDs.insert(thread.id)
                }
            } catch { unreadable += 1 }
        }
        if unreadable > 0 { result.warnings.append("本机 \(unreadable) 个会话正文不可读") }
        return result
    }

    public func validateOpenURL(_ urlString: String, context: PluginContext?) -> String? {
        guard urlString.count <= 4096,
            !urlString.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            let components = URLComponents(string: urlString), components.user == nil,
            components.password == nil, components.port == nil,
            components.scheme?.lowercased() == "codex",
            components.host == "threads",
            components.fragment == nil,
            let url = components.url,
            SourceOpening.codexURL(sessionID: String(components.path.dropFirst())) != nil
        else { return nil }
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

    public func openSessionURL(
        _ url: URL,
        context: PluginContext?,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        guard let application = SourceOpening.codexApplication() else {
            completion(
                HuantaiError.sourceUnavailable(
                    "未找到已安装的 Codex 应用。可在终端执行 codex resume " + String(url.path.dropFirst()) + "。"))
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
        if session.source == "Botmux" {
            return (session.openURL, session.openUnavailableReason)
        }
        let url = SourceOpening.codexURL(sessionID: session.id)
        return (url, url == nil ? "尚无已核验的来源链接，可显式配置映射" : nil)
    }

    public func owns(session: SessionRecord) -> Bool {
        !session.id.hasPrefix("remote:")
            && !session.id.hasPrefix("dsh:")
            && !session.id.hasPrefix("orca:")
            && !session.id.hasPrefix("alma:")
            && session.source != "DeepSeek Harness"
            && session.source != "Orca"
            && session.source != "Alma"
            && !session.id.contains(":")
    }

    public func sanitizeCachedSession(_ session: inout SessionRecord, context: PluginContext) {
        session.title = BuiltinSessionMetadata.displayTitle(session.title, id: session.id)
        session.source = BuiltinSessionMetadata.sourceName(session.source)
    }

    public func resetCache() {
        lock.lock()
        cachedLocalMetadata = nil
        cachedReplyCache = nil
        lock.unlock()
    }

    public static func defaultRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL
    {
        if let env = environment["HUANTAI_CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !env.isEmpty
        {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            ".codex", isDirectory: true)
    }

    private func resolveRoot(context: PluginContext) -> URL {
        context.optionPath() ?? defaultDirectory ?? Self.defaultRoot(environment: context.environment)
    }

    private func safeRolloutURL(path: String, allowedPrefixes: [String]) -> URL? {
        guard !path.isEmpty, path.hasPrefix("/") else { return nil }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        guard resolved.pathExtension == "jsonl",
            allowedPrefixes.contains(where: { resolved.path.hasPrefix($0) })
        else { return nil }
        return resolved
    }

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
        var skippingOversizedLine = false
        while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            for byte in chunk {
                if byte == 10 {
                    if !skippingOversizedLine,
                        let entry = try? decoder.decode(Entry.self, from: pending),
                        let title = BuiltinSessionMetadata.validDisplayTitle(entry.threadName)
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
                        id: id,
                        title: displayTitles[id] ?? BuiltinSessionMetadata.displayTitle(column(1), id: id),
                        cwd: column(2),
                        source: BuiltinSessionMetadata.sourceName(column(3)),
                        rolloutPath: column(4)))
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

    private func loadReplyCache(in dataDirectory: URL) throws -> ScanCache? {
        let url = dataDirectory.appendingPathComponent("reply-cache.json")
        guard fileManager.fileExists(atPath: url.path) else {
            cachedReplyCache = nil
            return nil
        }
        let stamp = try FileStamp(url: url)
        if let cached = cachedReplyCache, cached.stamp == stamp {
            return cached.value
        }
        let value = try HuantaiJSON.decoder().decode(ScanCache.self, from: Data(contentsOf: url))
        cachedReplyCache = (stamp, value)
        return value
    }

    private func saveReplyCache(_ value: ScanCache, in dataDirectory: URL) throws {
        let url = dataDirectory.appendingPathComponent("reply-cache.json")
        try HuantaiJSON.encoder().encode(value).write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        cachedReplyCache = (try FileStamp(url: url), value)
    }

    private struct ThreadMetadata {
        var id: String
        var title: String
        var cwd: String
        var source: String
        var rolloutPath: String
    }

    private struct ScanCache: Codable, Equatable {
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

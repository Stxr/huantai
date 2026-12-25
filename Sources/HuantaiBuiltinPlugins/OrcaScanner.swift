import CSQLite
import Darwin
import Foundation
import HuantaiCore

struct OrcaCodexAssociation: Equatable {
    var orcaSessionID: String
    var title: String?
    var cwd: String?
    var openURL: String
    var lastAIReplyAt: Date?
    var lastAIReplyPreview: String?
}

struct OrcaScanResult {
    var sessions: [SessionRecord]
    var codexAssociations: [String: OrcaCodexAssociation]
    var unreadable: Int
    var bridgeReady: Bool
}

/// Reads Orca's local session database and optional companion-bridge metadata without modifying Orca state.
final class OrcaScanner {
    private struct FileStamp: Equatable {
        var size: UInt64
        var modified: Date?
        var inode: UInt64?
    }
    private struct ScanStamp: Equatable {
        var db: FileStamp
        var wal: FileStamp?
        var shm: FileStamp?
        var workspaces: FileStamp?
        var agents: FileStamp?
        var events: FileStamp?
    }
    private struct WorkspaceEntry: Decodable {
        var id: String
        var kind: String?
        var name: String?
        var path: String?
        var branch: String?
        var hostId: String?
    }
    private struct WorkspaceSnapshot: Decodable {
        var workspaces: [WorkspaceEntry]
    }
    private struct BridgeAgentEntry: Decodable {
        var workspaceId: String
        var terminalId: String
        var title: String?
        var agent: String?
        var state: String?
        var stateStartedAt: Double?
        var sessionId: String?
    }
    private struct BridgeAgentsSnapshot: Decodable {
        var agents: [BridgeAgentEntry]
    }

    private var cachedRoot: String?
    private var cachedStamp: ScanStamp?
    private var cachedResult: OrcaScanResult?

    func reset() {
        cachedRoot = nil
        cachedStamp = nil
        cachedResult = nil
    }

    func scan(home: URL, diagnostics: inout ScanDiagnostics) throws -> OrcaScanResult {
        let root = home.resolvingSymlinksInPath().standardizedFileURL
        let dbURL = root.appendingPathComponent("agent-session-domain.db")
        let fm = FileManager.default
        guard fm.fileExists(atPath: dbURL.path),
            (try? dbURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
        else {
            throw HuantaiError.sourceUnavailable("Orca 会话数据库不存在或是软链接")
        }
        let bridgeDir = root.appendingPathComponent("huantai-bridge", isDirectory: true)
        let workspacesURL = bridgeDir.appendingPathComponent("workspaces.json")
        let agentsURL = bridgeDir.appendingPathComponent("agents.json")
        let eventsURL = bridgeDir.appendingPathComponent("events.json")
        guard let dbStamp = fileStamp(dbURL) else {
            throw HuantaiError.sourceUnavailable("Orca 会话数据库不可读")
        }
        let stamp = ScanStamp(
            db: dbStamp,
            wal: fileStamp(root.appendingPathComponent("agent-session-domain.db-wal")),
            shm: fileStamp(root.appendingPathComponent("agent-session-domain.db-shm")),
            workspaces: fileStamp(workspacesURL),
            agents: fileStamp(agentsURL),
            events: fileStamp(eventsURL))
        let bridgeReady = OrcaBridgeDiscovery.isReady(in: root.path)
        if cachedRoot == root.path, cachedStamp == stamp, var cached = cachedResult {
            cached.bridgeReady = bridgeReady
            diagnostics.unchangedFiles += 1
            return cached
        }

        let workspaces = readBridgeWorkspaces(in: root)
        let bridgeAgents = readBridgeAgents(in: root)

        var database: OpaquePointer?
        guard
            sqlite3_open_v2(dbURL.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
                == SQLITE_OK,
            let database
        else {
            if let database { sqlite3_close(database) }
            throw HuantaiError.sourceUnavailable("Orca 会话数据库不可读")
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 1000)

        let query = """
            SELECT
              r.session_id,
              json_extract(r.record_json, '$.provider'),
              json_extract(r.record_json, '$.location.workspaceId'),
              json_extract(r.record_json, '$.location.workspaceKind'),
              json_extract(r.record_json, '$.conversationName'),
              json_extract(r.record_json, '$.lastTurn.state'),
              json_extract(r.record_json, '$.lastTurn.at'),
              json_extract(r.record_json, '$.lastTurn.reply'),
              r.adopted_native_id,
              s.epoch
            FROM agent_session_tabs t
            JOIN agent_session_records r ON r.session_id = t.session_id
            LEFT JOIN journal_chat_state s ON s.session_id = r.session_id
            WHERE json_valid(r.record_json)
            ORDER BY t.position ASC
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw HuantaiError.sourceUnavailable("Orca 会话数据库格式暂不支持")
        }
        defer { sqlite3_finalize(statement) }

        var proseStatement: OpaquePointer?
        let proseQuery = """
            SELECT payload_json
            FROM journal_items
            WHERE session_id = ?1 AND epoch = ?2
              AND hidden = 0 AND root = 1 AND message_role = 'assistant'
              AND command_entry = 0 AND assistant_prose = 1
            ORDER BY sequence DESC, sequence_index DESC, ordinal DESC
            LIMIT 1
            """
        let hasProseStatement =
            sqlite3_prepare_v2(database, proseQuery, -1, &proseStatement, nil) == SQLITE_OK
        defer { if let proseStatement { sqlite3_finalize(proseStatement) } }

        var sessions: [SessionRecord] = []
        var codexAssociations: [String: OrcaCodexAssociation] = [:]
        var unreadable = 0
        var seenSessions = Set<String>()

        func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
            guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
                let ptr = sqlite3_column_text(stmt, index)
            else { return nil }
            return String(cString: ptr)
        }

        func columnDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
            guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
            let value = sqlite3_column_double(stmt, index)
            return value.isFinite ? value : nil
        }

        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            defer { step = sqlite3_step(statement) }
            guard let sessionID = columnText(statement, 0),
                OrcaOpenTarget.validIdentifier(sessionID),
                seenSessions.insert(sessionID).inserted
            else {
                unreadable += 1
                continue
            }
            let provider = columnText(statement, 1)?.lowercased() ?? ""
            let workspaceID = columnText(statement, 2) ?? ""
            let rawName = columnText(statement, 4)
            let lastTurnState = columnText(statement, 5)
            let lastTurnAtMS = columnDouble(statement, 6)
            let lastTurnReply = Self.clean(columnText(statement, 7), limit: 320)
            let adoptedNativeID = columnText(statement, 8)
            let epoch = columnText(statement, 9)

            let workspaceInfo = workspaces[workspaceID]
            let cwd = Self.resolveCWD(workspaceID: workspaceID, workspace: workspaceInfo)
            let title =
                Self.clean(rawName, limit: 200)
                ?? Self.clean(workspaceInfo?.name, limit: 200)
                ?? "Orca 会话 · " + String(sessionID.prefix(8))

            var replyAt: Date?
            var replyPreview: String?
            if let lastTurnReply, let ms = lastTurnAtMS, ms > 0 {
                replyAt = Date(timeIntervalSince1970: ms / 1000.0)
                replyPreview = lastTurnReply
            }

            // Also inspect the indexed latest assistant prose item when lastTurn is open or has no reply.
            if hasProseStatement, let proseStatement, let epoch, !epoch.isEmpty,
                replyPreview == nil || lastTurnState == "open"
            {
                if let prose = Self.readLatestProse(
                    statement: proseStatement, sessionID: sessionID, epoch: epoch)
                {
                    if replyAt == nil || (prose.at != nil && prose.at! >= replyAt!) {
                        replyAt = prose.at ?? replyAt
                        replyPreview = prose.text
                    }
                }
            }

            let openURL =
                SourceOpening.orcaURL(
                    workspaceID: workspaceID, dataDirectory: root, sessionID: sessionID)
                ?? SourceOpening.orcaURL

            let record = SessionRecord(
                id: "orca:" + sessionID,
                title: title,
                cwd: cwd,
                source: "Orca",
                machine: "本机",
                lastAIReplyAt: replyAt,
                lastAIReplyPreview: replyPreview,
                openURL: openURL)
            sessions.append(record)

            if provider == "codex", let nativeID = adoptedNativeID, !nativeID.isEmpty {
                let association = OrcaCodexAssociation(
                    orcaSessionID: sessionID,
                    title: Self.clean(rawName, limit: 200),
                    cwd: cwd.isEmpty ? nil : cwd,
                    openURL: openURL,
                    lastAIReplyAt: replyAt,
                    lastAIReplyPreview: replyPreview)
                if let existing = codexAssociations[nativeID] {
                    if let next = replyAt, existing.lastAIReplyAt.map({ next > $0 }) ?? true {
                        codexAssociations[nativeID] = association
                    }
                } else {
                    codexAssociations[nativeID] = association
                }
            }
        }
        guard step == SQLITE_DONE else {
            throw HuantaiError.sourceUnavailable("读取 Orca 会话元数据失败")
        }

        // Merge any live terminal agents reported by the companion Orca plugin.
        var seenTerminals = Set<String>()
        for agent in bridgeAgents {
            guard OrcaOpenTarget.validIdentifier(agent.terminalId),
                OrcaOpenTarget.validWorkspaceID(agent.workspaceId),
                seenTerminals.insert(agent.terminalId).inserted
            else { continue }
            let workspaceInfo = workspaces[agent.workspaceId]
            let cwd = Self.resolveCWD(workspaceID: agent.workspaceId, workspace: workspaceInfo)
            let title =
                Self.clean(agent.title, limit: 200)
                ?? Self.clean(workspaceInfo?.name, limit: 200)
                ?? "Orca 终端 · " + (agent.agent ?? String(agent.terminalId.prefix(8)))
            let openURL =
                SourceOpening.orcaURL(
                    workspaceID: agent.workspaceId, dataDirectory: root,
                    sessionID: agent.sessionId.flatMap { OrcaOpenTarget.validIdentifier($0) ? $0 : nil },
                    terminalID: agent.terminalId)
                ?? SourceOpening.orcaURL
            let stateDate = agent.stateStartedAt.flatMap {
                $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000.0) : nil
            }
            let terminalSessionKey = "term:" + agent.terminalId
            if agent.agent?.lowercased() == "codex", let nativeID = agent.sessionId, !nativeID.isEmpty,
                codexAssociations[nativeID] == nil
            {
                codexAssociations[nativeID] = OrcaCodexAssociation(
                    orcaSessionID: terminalSessionKey,
                    title: Self.clean(agent.title, limit: 200),
                    cwd: cwd.isEmpty ? nil : cwd,
                    openURL: openURL,
                    lastAIReplyAt: nil,
                    lastAIReplyPreview: nil)
            }
            sessions.append(
                SessionRecord(
                    id: "orca:" + terminalSessionKey,
                    title: title,
                    cwd: cwd,
                    source: "Orca",
                    machine: "本机",
                    lastAIReplyAt: stateDate,
                    lastAIReplyPreview: agent.state.map { "终端状态：\($0)" },
                    openURL: openURL))
        }

        diagnostics.fullReadFiles += 1
        let result = OrcaScanResult(
            sessions: sessions, codexAssociations: codexAssociations,
            unreadable: unreadable, bridgeReady: bridgeReady)
        cachedRoot = root.path
        cachedStamp = stamp
        cachedResult = result
        return result
    }

    private struct ProsePayload: Decodable {
        var observedAt: Double?
        var body: Body?
        struct Body: Decodable {
            var blocks: [Block]?
        }
        struct Block: Decodable {
            var type: String?
            var text: String?
        }
    }

    private static func readLatestProse(
        statement: OpaquePointer, sessionID: String, epoch: String
    ) -> (text: String, at: Date?)? {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, sessionID, -1, transient)
        sqlite3_bind_text(statement, 2, epoch, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW,
            let raw = sqlite3_column_text(statement, 0)
        else { return nil }
        let bytes = Int(sqlite3_column_bytes(statement, 0))
        guard bytes > 0, bytes <= 4 * 1024 * 1024 else { return nil }
        let data = Data(bytes: raw, count: bytes)
        guard let payload = try? JSONDecoder().decode(ProsePayload.self, from: data),
            let text = clean(
                payload.body?.blocks?.filter { $0.type == "text" }.compactMap(\.text).joined(
                    separator: " "), limit: 320)
        else { return nil }
        let date = payload.observedAt.flatMap {
            $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000.0) : nil
        }
        return (text, date)
    }

    private static func resolveCWD(workspaceID: String, workspace: WorkspaceEntry?) -> String {
        if let path = workspace?.path, let cleanPath = clean(path, limit: 1000) {
            return cleanPath
        }
        if let range = workspaceID.range(of: "::") {
            let suffix = String(workspaceID[range.upperBound...])
            if suffix.hasPrefix("/"), let cleanPath = clean(suffix, limit: 1000) {
                return cleanPath
            }
        }
        return ""
    }

    private func readBridgeWorkspaces(in root: URL) -> [String: WorkspaceEntry] {
        guard let data = readSecureBridgeFile(named: "workspaces.json", in: root, maxBytes: 2 * 1024 * 1024),
            let snapshot = try? JSONDecoder().decode(WorkspaceSnapshot.self, from: data)
        else { return [:] }
        var map: [String: WorkspaceEntry] = [:]
        for item in snapshot.workspaces where !item.id.isEmpty {
            map[item.id] = item
        }
        return map
    }

    private func readBridgeAgents(in root: URL) -> [BridgeAgentEntry] {
        guard let data = readSecureBridgeFile(named: "agents.json", in: root, maxBytes: 1 * 1024 * 1024),
            let snapshot = try? JSONDecoder().decode(BridgeAgentsSnapshot.self, from: data)
        else { return [] }
        return snapshot.agents
    }

    private func readSecureBridgeFile(named name: String, in root: URL, maxBytes: Int) -> Data? {
        let directory = root.appendingPathComponent("huantai-bridge", isDirectory: true)
        let directoryFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryFD >= 0 else { return nil }
        defer { Darwin.close(directoryFD) }
        var directoryInfo = stat()
        guard fstat(directoryFD, &directoryInfo) == 0,
            directoryInfo.st_uid == getuid(), directoryInfo.st_mode & 0o7777 == 0o700
        else { return nil }
        let descriptor = openat(directoryFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == getuid(), info.st_mode & 0o7777 == 0o600,
            info.st_size > 0, info.st_size <= maxBytes
        else { return nil }
        guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else {
            return nil
        }
        return data
    }

    private func fileStamp(_ url: URL) -> FileStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return FileStamp(
            size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
            modified: attributes[.modificationDate] as? Date,
            inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
    }

    private static func clean(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let value = text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        }
        let plain = String(String.UnicodeScalarView(value)).split(whereSeparator: \.isWhitespace).joined(
            separator: " ")
        return plain.isEmpty ? nil : String(plain.prefix(limit))
    }
}

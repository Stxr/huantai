import CSQLite
import Foundation
import XCTest

@testable import HuantaiBuiltinPlugins
@testable import HuantaiCore

final class OrcaTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        BuiltinPlugins.installAsDefault()
    }
    private func createOrcaDatabase(at url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let handle = try XCTUnwrap(db)
        let schema = """
            CREATE TABLE agent_session_records (
              session_id TEXT PRIMARY KEY,
              record_json TEXT NOT NULL,
              adopted_native_id TEXT GENERATED ALWAYS AS (
                CASE WHEN json_valid(record_json) THEN COALESCE(
                  json_extract(record_json,'$.providerHandleChain[#-1].handle.nativeId'),
                  json_extract(record_json,'$.providerHandleChain[#-1].handle.sessionId'),
                  json_extract(record_json,'$.providerHandleChain[#-1].handle.threadId')) END
              ) VIRTUAL
            );
            CREATE TABLE agent_session_tabs (
              tab_id TEXT PRIMARY KEY,
              session_id TEXT NOT NULL,
              position INTEGER NOT NULL
            );
            CREATE TABLE journal_chat_state (
              session_id TEXT PRIMARY KEY,
              workspace_id TEXT NOT NULL,
              epoch TEXT
            );
            CREATE TABLE journal_items (
              session_id TEXT NOT NULL,
              epoch TEXT NOT NULL,
              item_id TEXT NOT NULL,
              ordinal INTEGER NOT NULL,
              sequence INTEGER NOT NULL,
              sequence_index INTEGER NOT NULL,
              hidden INTEGER NOT NULL DEFAULT 0,
              root INTEGER NOT NULL DEFAULT 1,
              message_role TEXT,
              command_entry INTEGER NOT NULL DEFAULT 0,
              assistant_prose INTEGER NOT NULL DEFAULT 0,
              payload_json TEXT NOT NULL,
              PRIMARY KEY(session_id, epoch, item_id)
            );
            """
        XCTAssertEqual(sqlite3_exec(handle, schema, nil, nil, nil), SQLITE_OK)
        return handle
    }

    private func exec(_ db: OpaquePointer, _ sql: String) {
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    private func createCodexFixture(
        in codexRoot: URL, threadID: String, title: String, cwd: String, replyText: String,
        timestamp: String
    ) throws {
        let sessionsDir = codexRoot.appendingPathComponent("sessions/2026/11/27", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        let rollout = sessionsDir.appendingPathComponent("rollout-\(threadID).jsonl")
        let rolloutLine =
            """
            {"timestamp":"\(timestamp)","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"\(replyText)"}]}}
            """ + "\n"
        try rolloutLine.write(to: rollout, atomically: true, encoding: .utf8)

        var db: OpaquePointer?
        let stateURL = codexRoot.appendingPathComponent("state_5.sqlite")
        XCTAssertEqual(sqlite3_open(stateURL.path, &db), SQLITE_OK)
        let handle = try XCTUnwrap(db)
        defer { sqlite3_close(handle) }
        exec(
            handle,
            "CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, cwd TEXT, source TEXT, rollout_path TEXT);"
        )
        let escapedRollout = rollout.path.replacingOccurrences(of: "'", with: "''")
        exec(
            handle,
            "INSERT INTO threads VALUES ('\(threadID)', '\(title)', '\(cwd)', 'cli', '\(escapedRollout)');")
    }

    func testOrcaScannerReadsTabsJournalProseBridgeWorkspacesAndTerminalAgents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "huantai-orca-scan-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dbURL = root.appendingPathComponent("agent-session-domain.db")
        let db = try createOrcaDatabase(at: dbURL)
        defer { sqlite3_close(db) }

        let codexNativeID = "019f0000-0000-7000-8000-0000000000aa"
        let openCodexJSON = """
            {"schemaVersion":2,"sessionId":"orca-codex-1","location":{"workspaceId":"repo1::/tmp/demo/wt","workspaceKind":"git-worktree"},"provider":"codex","conversationName":"Orca Codex 会话","providerHandleChain":[{"handle":{"provider":"codex","threadId":"\(codexNativeID)"}}],"lastTurn":{"state":"settled","at":1795700000000,"reply":"来自 Orca 的最终回复"}}
            """
        let openAgyJSON = """
            {"schemaVersion":2,"sessionId":"orca-agy-1","location":{"workspaceId":"folder:folder-1","workspaceKind":"folder"},"provider":"antigravity","conversationName":"Orca AGY 会话","lastTurn":{"state":"open","at":1795700001000}}
            """
        let closedBotJSON = """
            {"schemaVersion":2,"sessionId":"orca-bot-closed","location":{"workspaceId":"folder:bot-1","workspaceKind":"folder"},"provider":"codex","conversationName":"Look around","lastTurn":{"state":"settled","at":1795700002000,"reply":"后台巡检"}}
            """
        exec(
            db,
            "INSERT INTO agent_session_records(session_id, record_json) VALUES ('orca-codex-1', '\(openCodexJSON)');"
        )
        exec(
            db,
            "INSERT INTO agent_session_records(session_id, record_json) VALUES ('orca-agy-1', '\(openAgyJSON)');"
        )
        exec(
            db,
            "INSERT INTO agent_session_records(session_id, record_json) VALUES ('orca-bot-closed', '\(closedBotJSON)');"
        )
        exec(db, "INSERT INTO agent_session_tabs VALUES ('tab-1', 'orca-codex-1', 0);")
        exec(db, "INSERT INTO agent_session_tabs VALUES ('tab-2', 'orca-agy-1', 1);")
        exec(db, "INSERT INTO journal_chat_state VALUES ('orca-agy-1', 'folder:folder-1', 'epoch-1');")
        let proseJSON = """
            {"observedAt":1795700005000,"body":{"kind":"message","role":"assistant","blocks":[{"type":"text","text":"AGY 最新进度回复"}]}}
            """
        exec(
            db,
            "INSERT INTO journal_items VALUES ('orca-agy-1', 'epoch-1', 'item-1', 1, 10, 0, 0, 1, 'assistant', 0, 1, '\(proseJSON)');"
        )

        // Write companion plugin metadata with 0700 dir / 0600 files.
        let bridgeDir = root.appendingPathComponent("huantai-bridge", isDirectory: true)
        try FileManager.default.createDirectory(
            at: bridgeDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let workspacesJSON = """
            {"updatedAt":1795700005000,"workspaces":[{"id":"folder:folder-1","kind":"folder","name":"清理大师","path":"/tmp/clean-master"}]}
            """
        let workspacesURL = bridgeDir.appendingPathComponent("workspaces.json")
        try workspacesJSON.write(to: workspacesURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: workspacesURL.path)

        let agentsJSON = """
            {"updatedAt":1795700006000,"agents":[{"workspaceId":"repo1::/tmp/demo/wt","terminalId":"term_99","title":"终端 Claude","agent":"claude","state":"done","stateStartedAt":1795700006000}]}
            """
        let agentsURL = bridgeDir.appendingPathComponent("agents.json")
        try agentsJSON.write(to: agentsURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: agentsURL.path)

        let scanner = OrcaScanner()
        var diagnostics = ScanDiagnostics()
        let result = try scanner.scan(home: root, diagnostics: &diagnostics)

        XCTAssertEqual(result.sessions.count, 3)
        XCTAssertNil(result.sessions.first(where: { $0.id.contains("orca-bot-closed") }))

        let agy = try XCTUnwrap(result.sessions.first(where: { $0.id == "orca:orca-agy-1" }))
        XCTAssertEqual(agy.title, "Orca AGY 会话")
        XCTAssertEqual(agy.cwd, "/tmp/clean-master")
        XCTAssertEqual(agy.lastAIReplyPreview, "AGY 最新进度回复")
        XCTAssertEqual(agy.lastAIReplyAt, Date(timeIntervalSince1970: 1_795_700_005))

        let term = try XCTUnwrap(result.sessions.first(where: { $0.id == "orca:term:term_99" }))
        XCTAssertEqual(term.title, "终端 Claude")
        XCTAssertTrue(term.openURL?.contains("terminal=term_99") == true)

        let association = try XCTUnwrap(result.codexAssociations[codexNativeID])
        XCTAssertEqual(association.orcaSessionID, "orca-codex-1")
        XCTAssertTrue(association.openURL.hasPrefix("orca://open?"))
        XCTAssertEqual(diagnostics.fullReadFiles, 1)

        // Unchanged scan hits cache.
        var warmDiagnostics = ScanDiagnostics()
        let warm = try scanner.scan(home: root, diagnostics: &warmDiagnostics)
        XCTAssertEqual(warm.sessions.count, 3)
        XCTAssertEqual(warmDiagnostics.unchangedFiles, 1)
        XCTAssertEqual(warmDiagnostics.fullReadFiles, 0)
    }

    func testCodexSessionHostedInOrcaPrefersOrcaOpenURLWithoutDuplicationAndRevertsWhenDisabled() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(
            "huantai-orca-merge-" + UUID().uuidString, isDirectory: true)
        let dataDir = base.appendingPathComponent("state", isDirectory: true)
        let codexDir = base.appendingPathComponent("codex", isDirectory: true)
        let orcaDir = base.appendingPathComponent("orca", isDirectory: true)
        let dshDir = base.appendingPathComponent("dsh", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: orcaDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let sharedThreadID = "019f0000-0000-7000-8000-0000000000bb"
        let standaloneCodexID = "019f0000-0000-7000-8000-0000000000cc"
        try createCodexFixture(
            in: codexDir, threadID: sharedThreadID, title: "共享 Codex 任务", cwd: "/tmp/wt",
            replyText: "旧回复", timestamp: "2026-11-26T10:00:00.000Z")

        // Insert a second standalone Codex thread directly.
        var codexDB: OpaquePointer?
        let codexStatePath = codexDir.appendingPathComponent("state_5.sqlite").path
        XCTAssertEqual(sqlite3_open(codexStatePath, &codexDB), SQLITE_OK)
        let cHandle = try XCTUnwrap(codexDB)
        exec(
            cHandle,
            "INSERT INTO threads VALUES ('\(standaloneCodexID)', '纯 Codex 任务', '/tmp/other', 'cli', '');")
        sqlite3_close(cHandle)

        // Create Orca DB containing sharedThreadID (Codex) + an Antigravity session.
        let orcaDB = try createOrcaDatabase(at: orcaDir.appendingPathComponent("agent-session-domain.db"))
        let sharedOrcaJSON = """
            {"schemaVersion":2,"sessionId":"orca-shared-1","location":{"workspaceId":"repo1::/tmp/wt","workspaceKind":"git-worktree"},"provider":"codex","conversationName":"共享 Codex 任务","providerHandleChain":[{"handle":{"provider":"codex","threadId":"\(sharedThreadID)"}}],"lastTurn":{"state":"settled","at":1795700100000,"reply":"Orca 最新回复"}}
            """
        let agyOrcaJSON = """
            {"schemaVersion":2,"sessionId":"orca-agy-only","location":{"workspaceId":"repo1::/tmp/agy","workspaceKind":"git-worktree"},"provider":"antigravity","conversationName":"仅 Orca 会话","lastTurn":{"state":"settled","at":1795700200000,"reply":"AGY 回复"}}
            """
        exec(
            orcaDB,
            "INSERT INTO agent_session_records(session_id, record_json) VALUES ('orca-shared-1', '\(sharedOrcaJSON)');"
        )
        exec(
            orcaDB,
            "INSERT INTO agent_session_records(session_id, record_json) VALUES ('orca-agy-only', '\(agyOrcaJSON)');"
        )
        exec(orcaDB, "INSERT INTO agent_session_tabs VALUES ('tab-shared', 'orca-shared-1', 0);")
        exec(orcaDB, "INSERT INTO agent_session_tabs VALUES ('tab-agy', 'orca-agy-only', 1);")
        sqlite3_close(orcaDB)

        let store = makeBuiltinStore(
            dataDirectory: dataDir, codexDirectory: codexDir,
            botmuxDirectory: base.appendingPathComponent("no-botmux"),
            deepSeekHarnessDirectory: dshDir, orcaDirectory: orcaDir)

        let snapshot = try store.refresh()
        // Expect 3 sessions total (no duplicate for sharedThreadID).
        XCTAssertEqual(snapshot.sessions.count, 3)

        let merged = try XCTUnwrap(snapshot.sessions.first(where: { $0.id == sharedThreadID }))
        XCTAssertEqual(merged.source, "Orca")
        XCTAssertEqual(merged.lastAIReplyPreview, "Orca 最新回复")
        let targetURL = try XCTUnwrap(merged.openURL.flatMap(URL.init(string:)))
        let target = try XCTUnwrap(OrcaOpenTarget(url: targetURL))
        XCTAssertEqual(target.workspaceID, "repo1::/tmp/wt")
        XCTAssertEqual(target.sessionID, "orca-shared-1")

        let standalone = try XCTUnwrap(snapshot.sessions.first(where: { $0.id == standaloneCodexID }))
        XCTAssertEqual(standalone.source, "Codex")
        XCTAssertEqual(standalone.openURL, SourceOpening.codexURL(sessionID: standaloneCodexID))

        let agyOnly = try XCTUnwrap(snapshot.sessions.first(where: { $0.id == "orca:orca-agy-only" }))
        XCTAssertEqual(agyOnly.source, "Orca")

        // Turning off Orca reverts sharedThreadID cleanly back to Codex.
        try store.setPluginEnabled(id: BuiltinPluginID.orca, enabled: false)
        let disabledSnapshot = try store.refresh()
        XCTAssertNil(disabledSnapshot.sessions.first(where: { $0.id == "orca:orca-agy-only" }))
        let reverted = try XCTUnwrap(disabledSnapshot.sessions.first(where: { $0.id == sharedThreadID }))
        XCTAssertEqual(reverted.source, "Codex")
        XCTAssertEqual(reverted.openURL, SourceOpening.codexURL(sessionID: sharedThreadID))

        // Re-enable Orca, verify cachedSnapshot() and fast refreshPlugin(id: "orca") pick up new replies
        // and revert closed Orca tabs without re-scanning Codex.
        try store.setPluginEnabled(id: BuiltinPluginID.orca, enabled: true)
        _ = try store.refresh()
        XCTAssertEqual(store.cachedSnapshot()?.sessions.count, 3)

        var updateDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open(orcaDir.appendingPathComponent("agent-session-domain.db").path, &updateDB),
            SQLITE_OK)
        let uHandle = try XCTUnwrap(updateDB)
        let updatedAgyJSON = """
            {"schemaVersion":2,"sessionId":"orca-agy-only","location":{"workspaceId":"repo1::/tmp/agy","workspaceKind":"git-worktree"},"provider":"antigravity","conversationName":"仅 Orca 会话","lastTurn":{"state":"settled","at":1795700999000,"reply":"即时新回复"}}
            """
        exec(
            uHandle,
            "UPDATE agent_session_records SET record_json = '\(updatedAgyJSON)' WHERE session_id = 'orca-agy-only';"
        )
        exec(uHandle, "DELETE FROM agent_session_tabs WHERE session_id = 'orca-shared-1';")
        sqlite3_close(uHandle)

        let fast = try store.refreshPlugin(id: BuiltinPluginID.orca, fallbackToFull: true)
        let updatedAgy = try XCTUnwrap(fast.sessions.first(where: { $0.id == "orca:orca-agy-only" }))
        XCTAssertEqual(updatedAgy.lastAIReplyPreview, "即时新回复")
        let closedShared = try XCTUnwrap(fast.sessions.first(where: { $0.id == sharedThreadID }))
        XCTAssertEqual(closedShared.source, "Codex")
        XCTAssertEqual(closedShared.openURL, SourceOpening.codexURL(sessionID: sharedThreadID))
    }
}

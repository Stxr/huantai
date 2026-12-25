import Foundation
import XCTest

@testable import HuantaiBuiltinPlugins
@testable import HuantaiCore

final class AlmaBridgeTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        BuiltinPlugins.installAsDefault()
    }
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { root.appendingPathComponent("alma-bridge/sessions.json") }
    private var store: SessionStore {
        makeBuiltinStore(
            dataDirectory: root, codexDirectory: root, botmuxDirectory: root,
            deepSeekHarnessDirectory: root, orcaDirectory: root)
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func write(_ sessions: String) throws {
        try Data("{\"version\":1,\"sessions\":[\(sessions)]}".utf8).write(to: file, options: .atomic)
    }

    func testPluginConfigurationAndMainRefresh() throws {
        let index = store
        try index.setPluginEnabled(id: BuiltinPluginID.codex, enabled: false)
        try index.setPluginEnabled(id: BuiltinPluginID.deepSeekHarness, enabled: false)
        try index.setPluginEnabled(id: BuiltinPluginID.orca, enabled: false)
        let now = floor(Date().timeIntervalSince1970) + 0.5
        try write(
            #"{"id":"abc","title":"测试","updatedAt":\#(now),"state":"running","model":"m","tool":"t","preview":"摘要","inputTokens":123,"outputTokens":34}"#
        )
        XCTAssertFalse(index.isPluginEnabled(id: BuiltinPluginID.alma))
        XCTAssertTrue(try index.refresh().sessions.isEmpty)
        try index.setPluginEnabled(id: BuiltinPluginID.alma, enabled: true)
        XCTAssertFalse(store.isPluginEnabled(id: BuiltinPluginID.codex))
        let record = try XCTUnwrap(index.refreshPlugin(id: BuiltinPluginID.alma).sessions.first)
        XCTAssertEqual(record.id, "alma:abc")
        XCTAssertEqual(record.title, "测试")
        XCTAssertEqual(record.lastAIReplyAt?.timeIntervalSince1970, now)
        XCTAssertEqual(record.lastAIReplyPreview, "摘要")
        XCTAssertEqual(record.tokenUsage?.totalTokens, 157)
        XCTAssertEqual(record.statusBadge, "运行中 · t")
        XCTAssertEqual(record.statusDetail, "运行中 · t · 模型 m")
        XCTAssertEqual(record.openURL, "alma://thread/abc")
        XCTAssertEqual(try store.snapshot().sessions, [record])
        XCTAssertEqual(try index.refresh().sessions, [record])
        try index.setFavorite(id: record.id, value: true)
        for state in [AlmaState.completed, .unknown, .idle] {
            try write(
                "{\"id\":\"abc\",\"title\":\"新标题\",\"updatedAt\":1798100001,\"state\":\"\(state.rawValue)\"}")
            let visible = try XCTUnwrap(
                index.refreshPlugin(id: BuiltinPluginID.alma).filteredSessions(favoritesOnly: true).first)
            XCTAssertFalse(visible.isCompleted)
            XCTAssertEqual(visible.statusBadge, state.title)
            XCTAssertNil(visible.lastAIReplyPreview)
            XCTAssertEqual(visible.title, "新标题")
        }
        try index.setCompleted(id: record.id, value: true)
        XCTAssertTrue(try XCTUnwrap(index.refreshPlugin(id: BuiltinPluginID.alma).sessions.first).isCompleted)
        try index.setPluginEnabled(id: BuiltinPluginID.alma, enabled: false)
        XCTAssertTrue(try index.refreshPlugin(id: BuiltinPluginID.alma).sessions.isEmpty)
        XCTAssertTrue(try index.refresh().sessions.isEmpty)
    }

    func testAtomicReplacementWithoutFullScan() throws {
        let index = store
        try index.setPluginEnabled(id: BuiltinPluginID.alma, enabled: true)
        let entry = #"{"id":"a","title":"A","updatedAt":100,"state":"idle"}"#
        try write(entry)
        var first = try index.refreshPlugin(id: BuiltinPluginID.alma)
        XCTAssertEqual(first.sources.map(\.id), ["alma"])
        let other = SessionRecord(id: "orca:keep", title: "B", cwd: "", source: "Orca", machine: "本机")
        first.sessions.append(other)
        try HuantaiJSON.encoder().encode(first).write(
            to: root.appendingPathComponent("index.json"), options: .atomic)
        for invalid in [
            "{", #"{"version":2,"sessions":[]}"#, "{\"version\":1,\"sessions\":[\(entry),\(entry)]}",
        ] {
            try Data(invalid.utf8).write(to: file, options: .atomic)
            XCTAssertEqual(try index.refreshPlugin(id: BuiltinPluginID.alma).sessions, first.sessions)
        }
        try write("")
        let empty = try index.refreshPlugin(id: BuiltinPluginID.alma)
        XCTAssertEqual(empty.sessions, [other])
        XCTAssertEqual(empty.sources.map(\.id), ["alma"])
    }

    private func emit(_ hook: String, _ input: String) throws {
        let event = #"{"hook":"\#(hook)","input":\#(input),"matcher":"private"}"#
        try store.receiveAlmaHook(Data(event.utf8))
    }

    private func first() throws -> AlmaBridge.Entry {
        try XCTUnwrap(AlmaBridge.read(from: store.almaBridgeDirectory).first)
    }

    func testHookLifecycleAndPrivacy() throws {
        try emit("thread.created", #"{"threadId":"a","title":"  First   title "}"#)
        XCTAssertEqual(try first().title, "First title")
        try emit("chat.message.willSend", #"{"threadId":"a","content":"private","model":"m"}"#)
        XCTAssertEqual(try first().state, .running)
        let sent = try first().updatedAt
        try emit("thread.activated", #"{"threadId":"a","title":"Second"}"#)
        XCTAssertEqual(try first().updatedAt, sent)
        XCTAssertEqual(try first().title, "Second")
        try emit(
            "chat.message.didReceive",
            #"{"threadId":"a","response":{"finishReason":"stop","finishReasonNormalized":"tool-calls","content":"private"}}"#
        )
        XCTAssertEqual(try first().state, .running)
        try emit(
            "chat.message.didReceive",
            #"{"threadId":"a","response":{"finishReason":"stop","content":"private","usage":{"promptTokens":12,"completionTokens":3}}}"#
        )
        let done = try first()
        XCTAssertEqual(done.usage?.totalTokens, 15)
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.model, "m")
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("private"))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        try emit("chat.message.didReceive", #"{"threadId":"a","response":{}}"#)
        XCTAssertEqual(try first().state, .unknown)
        XCTAssertNil(try first().usage)
        try emit("thread.deleted", #"{"threadId":"a"}"#)
        try emit("chat.message.didReceive", #"{"threadId":"a","response":{"finishReason":"stop"}}"#)
        XCTAssertTrue(try AlmaBridge.read(from: store.almaBridgeDirectory).isEmpty)
    }

    func testToolJoinsLegacyThreadOnlyAndExpires() throws {
        let tool = #"{"context":{"threadId":"a"},"tool":"Read","args":{"path":"private"},"result":"private"}"#
        try emit("tool.willExecute", tool)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try write(#"{"id":"a","title":"A","updatedAt":1,"state":"running","tool":"old","preview":"private"}"#)
        XCTAssertEqual(try first().state, .unknown)
        XCTAssertNil(try first().tool)
        try emit("tool.willExecute", tool)
        XCTAssertEqual(try first().tool, "Read")
        XCTAssertEqual(try first().state, .running)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("private"))
        try emit("tool.didExecute", #"{"threadId":"a","tool":"Other"}"#)
        XCTAssertEqual(try first().tool, "Read")
        try emit("tool.onError", tool)
        XCTAssertNil(try first().tool)
        XCTAssertEqual(try first().state, .running)
    }

    func testHookBoundsAndInvalidInput() throws {
        try emit("thread.created", #"{"threadId":"bad/path"}"#)
        try emit("other", #"{"threadId":"a"}"#)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try write(
            (1...500).map { #"{"id":"\#($0)","title":"A","updatedAt":\#($0),"state":"idle"}"# }.joined(
                separator: ","))
        try emit("thread.created", #"{"threadId":"new"}"#)
        let rows = try AlmaBridge.read(from: store.almaBridgeDirectory)
        XCTAssertEqual(rows.count, 500)
        XCTAssertEqual(rows.first?.id, "new")
        XCTAssertEqual(rows.last?.id, "2")
        let invalid = Data(#"{"version":2,"sessions":[]}"#.utf8)
        try invalid.write(to: file)
        XCTAssertThrowsError(try emit("thread.created", #"{"threadId":"new"}"#))
        XCTAssertEqual(try Data(contentsOf: file), invalid)
    }

    func testThreadURLs() {
        let valid = "alma://thread/ab_1-2"
        XCTAssertEqual(SessionStore.validatedOpenURL(valid), valid)
        for bad in [
            "alma://other/a", "alma://thread/", "alma://thread/..", valid + "/b",
            valid + "?id=2", valid + "#x", valid + "%2Fother",
        ] {
            XCTAssertNil(SessionStore.validatedOpenURL(bad))
        }
    }
}

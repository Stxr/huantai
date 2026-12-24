import Foundation
import XCTest

@testable import HuantaiCore

final class RemoteCodexTests: XCTestCase {
    private let nativeID = "019f9d97-401f-7942-b6ba-4cda42ca604e"
    private let target = RemoteTarget(
        id: "example", name: "测试主机", host: "user@example", sessionRoot: "/srv/codex", botmuxEnabled: true)

    func testRemoteDeepLinkIncludesValidatedHostAndRejectsExtraActions() throws {
        let link = try XCTUnwrap(SourceOpening.codexURL(sessionID: nativeID, remoteHost: "dev"))
        let components = try XCTUnwrap(URLComponents(string: link))
        XCTAssertEqual(components.path, "/" + nativeID)
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "hostId", value: "remote-ssh-discovered:dev")])
        XCTAssertEqual(SessionStore.validatedOpenURL(link), link)
        let userHost = try XCTUnwrap(SourceOpening.codexURL(sessionID: nativeID, remoteHost: "user@example"))
        XCTAssertEqual(URLComponents(string: userHost)?.queryItems?.first?.value, "remote-ssh-discovered:user%40example")
        XCTAssertEqual(SessionStore.validatedOpenURL(userHost), userHost)
        XCTAssertNotNil(SessionStore.validatedOpenURL(SourceOpening.codexURL(sessionID: nativeID)!))
        for suffix in ["&prompt=run", "&hostId=local", "#other"] {
            XCTAssertNil(SessionStore.validatedOpenURL(link + suffix))
        }
        for query in ["hostId=local", "hostId=remote-ssh-discovered:", "hostId=remote-ssh-discovered:dev%26prompt%3Dbad", "prompt=run", ""] {
            XCTAssertNil(SessionStore.validatedOpenURL("codex://threads/" + nativeID + "?" + query))
        }
    }

    func testLegacyCachedRemoteCodexGetsHostRouteWithBotmuxEnabled() throws {
        var record = try makeRecord()
        record.openURL = nil
        record.openUnavailableReason = "legacy warning"
        let restored = RemoteCodexReader.applyingBotmuxPreference(record, target: target)
        XCTAssertEqual(restored.openURL, SourceOpening.codexURL(sessionID: nativeID, remoteHost: target.host))
        XCTAssertNil(restored.openUnavailableReason)
    }

    func testTargetValidationAndIdentityIsolation() throws {
        try RemoteCodexReader.validate(target)
        for host in ["-oProxyCommand=bad", "host;echo bad", "user@host\n"] {
            XCTAssertThrowsError(try RemoteCodexReader.validate(RemoteTarget(id: "x", name: "x", host: host)))
        }
        for root in ["relative/path", "/bad\npath", ""] {
            XCTAssertThrowsError(
                try RemoteCodexReader.validate(
                    RemoteTarget(id: "x", name: "x", host: "example", sessionRoot: root)))
        }
        var renamed = target
        renamed.name = "新名称"
        XCTAssertEqual(RemoteCodexReader.prefix(target), RemoteCodexReader.prefix(renamed))
        renamed.host = "other-host"
        XCTAssertNotEqual(RemoteCodexReader.prefix(target), RemoteCodexReader.prefix(renamed))
        renamed = target
        renamed.sessionRoot = "/other"
        XCTAssertNotEqual(RemoteCodexReader.prefix(target), RemoteCodexReader.prefix(renamed))
    }

    func testConfiguredRemoteWorksWithLocalDisabledAndPersistsTaskState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore(directory)
        let record = try makeRecord()
        store.remoteScanner = RemoteCodexScanner { _ in [record] }
        try store.setSessionSource(.codex, enabled: false)
        try store.setSessionSource(.deepSeekHarness, enabled: false)
        try store.setRemoteTarget(target)
        var snapshot = try store.refreshRemotes()
        XCTAssertEqual(snapshot.sessions.map(\.id), [record.id])
        XCTAssertEqual(snapshot.sessions.first?.openURL, SourceOpening.codexURL(sessionID: nativeID, remoteHost: target.host))
        XCTAssertNil(snapshot.sessions.first?.openUnavailableReason)
        try store.setFavorite(id: record.id, value: true)
        try store.setCompleted(id: record.id, value: true)
        try store.setSessionDirectory(.codex, path: directory.appendingPathComponent("other-local").path)
        snapshot = try store.snapshot()
        XCTAssertEqual(snapshot.sessions.count, 1)
        XCTAssertTrue(snapshot.sessions[0].isFavorite)
        XCTAssertTrue(snapshot.sessions[0].isCompleted)
        XCTAssertEqual(snapshot.sessions[0].openURL, SourceOpening.codexURL(sessionID: nativeID, remoteHost: target.host))

        let restarted = makeStore(directory)
        restarted.remoteScanner = RemoteCodexScanner { _ in throw HuantaiError.sourceUnavailable("offline") }
        snapshot = try restarted.refreshRemotes()
        XCTAssertEqual(snapshot.sessions.count, 1)
        XCTAssertTrue(snapshot.sources.last!.status.contains("显示上次缓存"))
        XCTAssertTrue(snapshot.sessions[0].isFavorite)
        try restarted.removeRemoteTarget(id: target.id)
        XCTAssertTrue(try restarted.snapshot().sessions.isEmpty)
        XCTAssertTrue(try restarted.refresh().sessions.isEmpty)
    }

    func testChangingHostDoesNotInheritOldCache() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore(directory)
        let record = try makeRecord()
        store.remoteScanner = RemoteCodexScanner { target in
            if target.host == "user@example" { return [record] }
            throw HuantaiError.sourceUnavailable("offline")
        }
        try store.setRemoteTarget(target)
        _ = try store.refreshRemotes()
        var changed = target
        changed.host = "other"
        try store.setRemoteTarget(changed)
        XCTAssertTrue(try store.snapshot().sessions.isEmpty)
        XCTAssertTrue(try store.refreshRemotes().sessions.isEmpty)
    }

    func testBackgroundReadReturnsImmediatelyAndCoalescesConcurrentScans() throws {
        let started = expectation(description: "reader started")
        let gate = DispatchSemaphore(value: 0)
        let record = try makeRecord()
        let scanner = RemoteCodexScanner { _ in
            started.fulfill()
            _ = gate.wait(timeout: .now() + 5)
            return [record]
        }
        XCTAssertTrue(scanner.scan(target, cached: []).sessions.isEmpty)
        wait(for: [started], timeout: 2)
        for _ in 0..<10 { XCTAssertTrue(scanner.scan(target, cached: []).sessions.isEmpty) }
        gate.signal()
        XCTAssertEqual(scanner.scan(target, cached: [], wait: true).sessions.count, 1)
    }

    func testRemoteBotmuxRouteSurvivesRefreshAndRestartAndMappingOverrides() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore(directory)
        let link = SourceOpening.feishuThreadURL(chatID: "oc_fixture", threadID: "omt_topic")!
        var record = try makeRecord()
        record.source = "Botmux"
        record.openURL = link
        record.openUnavailableReason = nil
        let remoteRecord = record
        store.remoteScanner = RemoteCodexScanner { _ in [remoteRecord] }
        try store.setRemoteTarget(target)
        XCTAssertEqual(try store.refreshRemotes().sessions.first?.openURL, link)
        XCTAssertEqual(try store.refresh().sessions.first?.source, "Botmux")
        XCTAssertEqual(try makeStore(directory).snapshot().sessions.first?.openURL, link)
        let mapped = SourceOpening.feishuChatURL(chatID: "oc_override")!
        try store.setOpenMapping(id: record.id, url: mapped)
        XCTAssertEqual(try store.refresh().sessions.first?.openURL, mapped)
    }

    func testBotmuxDoesNotGuessMissingOrAmbiguousTopicTargets() throws {
        func route(_ json: String) throws -> RemoteBotmuxRoute {
            try JSONDecoder().decode(RemoteBotmuxRoute.self, from: Data(json.utf8))
        }
        let missing = try route(#"{"scope":"thread","chatId":"oc_valid"}"#)
        XCTAssertNil(missing.url)
        let invalid = try route(#"{"scope":"chat","chatId":"oc_bad?inject"}"#)
        XCTAssertNil(invalid.url)
        let a = try route(#"{"scope":"chat","chatId":"oc_a"}"#)
        let b = try route(#"{"scope":"chat","chatId":"oc_b"}"#)
        XCTAssertNil(RemoteBotmuxRoute.opening([a, b]).url)
        XCTAssertEqual(RemoteBotmuxRoute.opening([a, a]).url, a.url)
        let legacy = try JSONDecoder().decode(
            RemoteTarget.self,
            from: Data(#"{"id":"legacy","name":"legacy","host":"example","sessionRoot":"~/.codex"}"#.utf8))
        XCTAssertNil(legacy.botmuxRoot)
        XCTAssertTrue(legacy.botmuxEnabled)
        XCTAssertFalse(RemoteTarget(id: "new", name: "new", host: "example").botmuxEnabled)
    }

    func testDisablingBotmuxClearsOfflineRoutesAndPreservesExplicitMappings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore(directory)
        var record = try makeRecord()
        record.source = "Botmux"
        record.openURL = SourceOpening.feishuChatURL(chatID: "oc_fixture")
        let remoteRecord = record
        store.remoteScanner = RemoteCodexScanner { target in
            if !target.botmuxEnabled { throw HuantaiError.sourceUnavailable("offline") }
            return [remoteRecord]
        }
        try store.setRemoteTarget(target)
        _ = try store.refreshRemotes()
        try store.setFavorite(id: record.id, value: true)
        var disabled = target
        disabled.botmuxEnabled = false
        disabled.botmuxRoot = ""
        try store.setRemoteTarget(disabled)
        XCTAssertEqual(try store.snapshot().sessions.first?.openURL, SourceOpening.codexURL(sessionID: nativeID, remoteHost: target.host))
        let refreshed = try store.refreshRemotes()
        XCTAssertEqual(refreshed.sessions.first?.source, "Codex")
        XCTAssertEqual(refreshed.sessions.first?.openURL, SourceOpening.codexURL(sessionID: nativeID, remoteHost: target.host))
        XCTAssertEqual(refreshed.sessions.first?.isFavorite, true)
        let restarted = makeStore(directory)
        XCTAssertFalse(try restarted.configuration().remoteTargets[0].botmuxEnabled)
        XCTAssertEqual(try restarted.snapshot().sessions.first?.openURL, SourceOpening.codexURL(sessionID: nativeID, remoteHost: target.host))
        let mapping = SourceOpening.feishuChatURL(chatID: "oc_manual")!
        try restarted.setOpenMapping(id: record.id, url: mapping)
        XCTAssertEqual(try restarted.snapshot().sessions.first?.openURL, mapping)
    }

    private func makeRecord() throws -> SessionRecord {
        let data = Data(
            "[{\"id\":\"\(nativeID)\",\"title\":\"远端任务\",\"cwd\":\"/srv/project\",\"reply\":1000,\"preview\":\"已完成\"}]"
                .utf8)
        return try XCTUnwrap(RemoteCodexReader.decode(data, target: target).first)
    }
    private func makeStore(_ directory: URL) -> SessionStore {
        SessionStore(
            dataDirectory: directory, codexDirectory: directory.appendingPathComponent("missing"),
            botmuxDirectory: directory.appendingPathComponent("botmux"),
            deepSeekHarnessDirectory: directory.appendingPathComponent("dsh"),
            orcaDirectory: directory.appendingPathComponent("orca"))
    }
}

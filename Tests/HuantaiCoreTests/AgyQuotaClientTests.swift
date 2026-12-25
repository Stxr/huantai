import Foundation
import XCTest

@testable import HuantaiBuiltinPlugins
@testable import HuantaiCore

final class AgyQuotaClientTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        BuiltinPlugins.installAsDefault()
    }
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "huantai-agy-client-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func executable(output: String, exitCode: Int = 0, delay: Bool = false) throws -> URL {
        let url = root.appendingPathComponent("synthetic-agy")
        let script = """
            #!/bin/sh
            if [ "$1" != "--print" ] || [ "$2" != "/usage" ] || [ "$3" != "--output-format" ] || [ "$4" != "json" ]; then
              exit 64
            fi
            \(delay ? "exec /bin/sleep 2" : "printf '%s\\n' '" + output + "'")
            exit \(exitCode)
            """
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    func testFetchesGroupsAndWindowsWithoutPersistingRawDescriptions() throws {
        let payload = #"""
            {"conversation_id":"PRIVATE_CONV_ID","status":"SUCCESS","command":{"name":"usage","data":{"description":"PRIVATE_DESC","groups":[{"name":"Gemini Models","description":"PRIVATE_GROUP_DESC","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.87,"reset_time":"2026-12-03T07:12:45Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":0.93,"reset_time":"2026-11-27T08:00:27Z"}]},{"name":"Claude and GPT models","description":"PRIVATE_3P_DESC","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":0.335,"reset_time":"2026-12-01T13:15:00Z"},{"id":"3p-5h","window":"5h","remaining_fraction":0.67,"reset_time":"2026-11-27T07:21:27Z"}]}]}}}
            """#
        let snapshot = try AgyQuotaClient().fetch(executable: executable(output: payload), timeout: 2)
        XCTAssertEqual(snapshot.pluginID, BuiltinPluginID.agyQuota)
        XCTAssertEqual(snapshot.status, "AGY CLI 实时读取")
        XCTAssertEqual(snapshot.source, "agy-cli")
        XCTAssertNotNil(snapshot.observedAt)
        XCTAssertEqual(snapshot.tracks.count, 2)

        let gemini = try XCTUnwrap(snapshot.track(id: "gemini"))
        XCTAssertEqual(gemini.name, "Gemini")
        XCTAssertEqual(try XCTUnwrap(gemini.primaryWindow?.usedPercent), 13.0, accuracy: 0.0001)
        XCTAssertEqual(gemini.primaryWindow?.windowDurationMins, 10080)
        XCTAssertEqual(try XCTUnwrap(gemini.secondaryWindows.first?.usedPercent), 7.0, accuracy: 0.0001)
        XCTAssertEqual(gemini.secondaryWindows.first?.windowDurationMins, 300)

        let claude = try XCTUnwrap(snapshot.track(id: "claude-gpt"))
        XCTAssertEqual(claude.name, "Claude & GPT")
        XCTAssertEqual(try XCTUnwrap(claude.primaryWindow?.usedPercent), 66.5, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(claude.secondaryWindows.first?.usedPercent), 33.0, accuracy: 0.0001)

        let persisted = String(decoding: try HuantaiJSON.encoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(persisted.contains("PRIVATE_"))
    }

    func testRejectsFailedStatusInvalidFractionsNonZeroExitAndTimeout() throws {
        let failed = try executable(output: #"{"status":"ERROR","command":{"name":"usage"}}"#)
        XCTAssertThrowsError(try AgyQuotaClient().fetch(executable: failed, timeout: 2)) { error in
            XCTAssertEqual(error as? AgyQuotaError, .commandFailed)
        }

        let exited = try executable(output: "{}", exitCode: 2)
        XCTAssertThrowsError(try AgyQuotaClient().fetch(executable: exited, timeout: 2)) { error in
            XCTAssertEqual(error as? AgyQuotaError, .processExited(code: 2))
        }

        let invalidFractions = try executable(
            output:
                #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":1.5,"reset_time":"2026-12-03T07:12:45Z"}]}]}}}"#
        )
        XCTAssertThrowsError(try AgyQuotaClient().fetch(executable: invalidFractions, timeout: 2)) { error in
            XCTAssertEqual(error as? AgyQuotaError, .invalidResponse)
        }

        let slow = try executable(output: "", delay: true)
        XCTAssertThrowsError(try AgyQuotaClient().fetch(executable: slow, timeout: 0.1)) { error in
            XCTAssertEqual(error as? AgyQuotaError, .timeout)
        }

        XCTAssertThrowsError(
            try AgyQuotaClient().fetch(executable: root.appendingPathComponent("missing"))
        ) { error in
            XCTAssertEqual(error as? AgyQuotaError, .executableUnavailable)
        }
    }

    func testSessionStoreRefreshUsageMergesMultipleQuotaPluginsIndependently() throws {
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let reset = Date(timeIntervalSince1970: 1_796_281_965)
        let agySnap = QuotaProviderSnapshot(
            pluginID: BuiltinPluginID.agyQuota, name: "AGY",
            tracks: [
                QuotaTrack(
                    id: "gemini", name: "Gemini",
                    windows: [
                        QuotaWindow(
                            id: "weekly", label: "周额度", usedPercent: 15, windowDurationMins: 10080,
                            resetsAt: reset, isPrimary: true),
                        QuotaWindow(
                            id: "5h", label: "5h", usedPercent: 10, windowDurationMins: 300, resetsAt: reset),
                    ])
            ],
            observedAt: Date(), status: "AGY CLI 实时读取", source: "agy-cli")

        let codexSnap = QuotaProviderSnapshot(
            pluginID: BuiltinPluginID.codexQuota, name: "Codex",
            tracks: [
                QuotaTrack(
                    id: "default", name: "Codex",
                    windows: [
                        QuotaWindow(
                            id: "weekly", label: "周额度", usedPercent: 40, windowDurationMins: 10080,
                            resetsAt: reset, isPrimary: true)
                    ])
            ],
            observedAt: Date(), status: "Codex app-server 实时读取", source: "codex-app-server")

        let reg1 = PluginRegistry()
        reg1.register(
            StubQuotaPlugin(id: BuiltinPluginID.codexQuota, name: "Codex") { _ in
                throw CodexRateLimitsError.executableUnavailable
            })
        reg1.register(StubQuotaPlugin(id: BuiltinPluginID.agyQuota, name: "AGY") { _ in agySnap })
        let store1 = SessionStore(dataDirectory: dataDir, registry: reg1)
        let agyOnly = try store1.refreshUsage()
        XCTAssertNil(agyOnly.provider(id: BuiltinPluginID.codexQuota)?.tracks.first?.primaryWindow)
        XCTAssertTrue(agyOnly.provider(id: BuiltinPluginID.codexQuota)?.status.contains("额度读取失败") == true)
        XCTAssertEqual(agyOnly.provider(id: BuiltinPluginID.agyQuota)?.tracks.count, 1)
        XCTAssertEqual(agyOnly.provider(id: BuiltinPluginID.agyQuota)?.status, "AGY CLI 实时读取")

        let reg2 = PluginRegistry()
        reg2.register(StubQuotaPlugin(id: BuiltinPluginID.codexQuota, name: "Codex") { _ in codexSnap })
        reg2.register(
            StubQuotaPlugin(id: BuiltinPluginID.agyQuota, name: "AGY") { _ in
                throw AgyQuotaError.timeout
            })
        let store2 = SessionStore(dataDirectory: dataDir, registry: reg2)
        let codexOnly = try store2.refreshUsage()
        XCTAssertEqual(
            codexOnly.provider(id: BuiltinPluginID.codexQuota)?.tracks.first?.primaryWindow?.usedPercent, 40)
        XCTAssertEqual(codexOnly.provider(id: BuiltinPluginID.agyQuota)?.tracks.count, 1)
        XCTAssertTrue(codexOnly.provider(id: BuiltinPluginID.agyQuota)?.status.contains("显示上次读取") == true)

        let reg3 = PluginRegistry()
        reg3.register(
            StubQuotaPlugin(id: BuiltinPluginID.codexQuota, name: "Codex") { _ in
                throw CodexRateLimitsError.timeout
            })
        reg3.register(
            StubQuotaPlugin(id: BuiltinPluginID.agyQuota, name: "AGY") { _ in throw AgyQuotaError.timeout })
        let store3 = SessionStore(dataDirectory: dataDir, registry: reg3)
        XCTAssertThrowsError(try store3.refreshUsage())

        let persisted = store3.cachedUsage()
        XCTAssertEqual(
            persisted.provider(id: BuiltinPluginID.codexQuota)?.tracks.first?.primaryWindow?.usedPercent, 40)
        XCTAssertEqual(persisted.provider(id: BuiltinPluginID.agyQuota)?.tracks.count, 1)
    }
}

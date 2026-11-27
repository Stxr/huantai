import Foundation
import XCTest

@testable import HuantaiCore

final class AgyQuotaClientTests: XCTestCase {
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
        let summary = try AgyQuotaClient().fetch(executable: executable(output: payload), timeout: 2)
        XCTAssertEqual(summary.status, "AGY CLI 实时读取")
        XCTAssertEqual(summary.source, "agy-cli")
        XCTAssertNotNil(summary.observedAt)
        XCTAssertEqual(summary.groups.count, 2)

        let gemini = try XCTUnwrap(summary.group(id: "gemini"))
        XCTAssertEqual(gemini.displayName, "Gemini")
        XCTAssertEqual(try XCTUnwrap(gemini.weekly?.usedPercent), 13.0, accuracy: 0.0001)
        XCTAssertEqual(gemini.weekly?.windowDurationMins, 10080)
        XCTAssertEqual(try XCTUnwrap(gemini.fiveHour?.usedPercent), 7.0, accuracy: 0.0001)
        XCTAssertEqual(gemini.fiveHour?.windowDurationMins, 300)

        let claude = try XCTUnwrap(summary.group(id: "claude-gpt"))
        XCTAssertEqual(claude.displayName, "Claude & GPT")
        XCTAssertEqual(try XCTUnwrap(claude.weekly?.usedPercent), 66.5, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(claude.fiveHour?.usedPercent), 33.0, accuracy: 0.0001)

        let persisted = String(decoding: try HuantaiJSON.encoder().encode(summary), as: UTF8.self)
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

    func testSessionStoreRefreshUsageMergesCodexAndAgyIndependently() throws {
        let store = SessionStore(
            dataDirectory: root.appendingPathComponent("data", isDirectory: true),
            codexDirectory: root.appendingPathComponent("codex", isDirectory: true),
            botmuxDirectory: root.appendingPathComponent("botmux", isDirectory: true),
            deepSeekHarnessDirectory: root.appendingPathComponent("dsh", isDirectory: true))
        let reset = Date(timeIntervalSince1970: 1_796_281_965)
        let agySummary = AgyUsageSummary(
            groups: [
                AgyUsageGroup(
                    id: "gemini", name: "Gemini Models",
                    weekly: UsageWindow(usedPercent: 15, windowDurationMins: 10080, resetsAt: reset),
                    fiveHour: UsageWindow(usedPercent: 10, windowDurationMins: 300, resetsAt: reset))
            ],
            observedAt: Date(), status: "AGY CLI 实时读取", source: "agy-cli")

        let agyOnly = try store.refreshUsage(
            fetchCodex: { throw CodexRateLimitsError.executableUnavailable },
            fetchAgy: { agySummary })
        XCTAssertNil(agyOnly.weekly)
        XCTAssertTrue(agyOnly.status.contains("额度读取失败"))
        XCTAssertEqual(agyOnly.agy?.groups.count, 1)
        XCTAssertEqual(agyOnly.agy?.status, "AGY CLI 实时读取")

        let codexSummary = UsageSummary(
            weekly: UsageWindow(usedPercent: 40, windowDurationMins: 10080, resetsAt: reset),
            observedAt: Date(), status: "Codex app-server 实时读取", source: "codex-app-server")
        let codexOnly = try store.refreshUsage(
            fetchCodex: { codexSummary },
            fetchAgy: { throw AgyQuotaError.timeout })
        XCTAssertEqual(codexOnly.weekly?.usedPercent, 40)
        XCTAssertEqual(codexOnly.agy?.groups.count, 1)
        XCTAssertTrue(codexOnly.agy?.status.contains("显示上次读取") == true)

        XCTAssertThrowsError(
            try store.refreshUsage(
                fetchCodex: { throw CodexRateLimitsError.timeout },
                fetchAgy: { throw AgyQuotaError.timeout })
        )
        let persisted = try store.snapshot().usage
        XCTAssertEqual(persisted.weekly?.usedPercent, 40)
        XCTAssertEqual(persisted.agy?.groups.count, 1)
    }
}

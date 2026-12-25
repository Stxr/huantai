import Foundation
import XCTest

@testable import HuantaiBuiltinPlugins
@testable import HuantaiCore

final class CodexRateLimitsClientTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        BuiltinPlugins.installAsDefault()
    }
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "huantai-rate-client-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func executable(response: String, delay: Bool = false, excludeDetails: Bool = false) throws -> URL
    {
        let url = root.appendingPathComponent("synthetic-app-server")
        let script = """
            #!/bin/sh
            IFS= read -r initialize
            case "$initialize" in
              *'"method":"initialize"'*'"explicitGatewayOauth":true'*) ;;
              *) printf '%s\\n' '{"id":1,"error":{"code":-999,"message":"SYNTHETIC_BAD_HANDSHAKE"}}'; exit 1 ;;
            esac
            printf '%s\\n' '{"id":1,"result":{"userAgent":"synthetic","codexHome":"SYNTHETIC_HOME_MUST_NOT_PERSIST"}}'
            IFS= read -r initialized
            case "$initialized" in
              *'"method":"initialized"'*) ;;
              *) exit 1 ;;
            esac
            IFS= read -r usage
            case "$usage" in
              *'"method":"account/rateLimits/read"'*'"excludeResetCreditDetails":\(excludeDetails)'*|*'"method":"account\\/rateLimits\\/read"'*'"excludeResetCreditDetails":\(excludeDetails)'*) ;;
              *) printf '%s\\n' '{"id":2,"error":{"code":-999,"message":"SYNTHETIC_BAD_READ"}}'; exit 1 ;;
            esac
            \(delay ? "exec /bin/sleep 2" : "printf '%s\\n' '" + response + "'")
            """
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    func testDocumentedHandshakeReadsWeeklyCountAndIgnoresPrivateCreditFields() throws {
        let response = """
            {"id":2,"result":{"rateLimits":{"primary":{"usedPercent":99,"windowDurationMins":300,"resetsAt":1791240000},"secondary":null},"rateLimitsByLimitId":{"codex":{"primary":null,"secondary":{"usedPercent":48,"windowDurationMins":10080,"resetsAt":1791240000}}},"rateLimitResetCredits":{"availableCount":"2","credits":[{"id":"SYNTHETIC_CREDIT_MUST_NOT_PERSIST"}]},"accountId":"SYNTHETIC_ACCOUNT_MUST_NOT_PERSIST","rateLimitUpsell":{"body":"SYNTHETIC_BANNER_MUST_NOT_PERSIST"}}}
            """
        let snapshot = try CodexRateLimitsClient().fetch(
            executable: executable(response: response), timeout: 2)
        let track = try XCTUnwrap(snapshot.tracks.first)
        XCTAssertEqual(track.primaryWindow?.usedPercent, 48)
        XCTAssertEqual(track.primaryWindow?.windowDurationMins, 10080)
        XCTAssertEqual(track.primaryWindow?.resetsAt.timeIntervalSince1970, 1_791_240_000)
        XCTAssertEqual(track.resetCount, 2)
        XCTAssertNotNil(snapshot.observedAt)
        XCTAssertEqual(snapshot.status, "Codex app-server 实时读取")
        XCTAssertEqual(snapshot.source, "codex-app-server")
        let persisted = String(decoding: try HuantaiJSON.encoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(persisted.contains("SYNTHETIC_ACCOUNT"))
        XCTAssertFalse(persisted.contains("SYNTHETIC_CREDIT"))
        XCTAssertFalse(persisted.contains("SYNTHETIC_BANNER"))
        XCTAssertFalse(persisted.contains("SYNTHETIC_HOME"))
    }

    func testDesktopEnvironmentResolvesLauncherRuntimeWithoutShellPath() throws {
        let response = """
            {"id":2,"result":{"rateLimits":{"secondary":{"usedPercent":32,"windowDurationMins":10080,"resetsAt":1795015570}}}}
            """
        let launcher = try executable(response: response)
        let script = try String(contentsOf: launcher, encoding: .utf8)
            .replacingOccurrences(of: "#!/bin/sh", with: "#!/usr/bin/env huantai-synthetic-runtime")
        try Data(script.utf8).write(to: launcher)
        let runtime = root.appendingPathComponent("huantai-synthetic-runtime")
        try Data("#!/bin/sh\nexec /bin/sh \"$@\"\n".utf8).write(to: runtime)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtime.path)

        for environment in [["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], [:]] {
            let snapshot = try CodexRateLimitsClient(environment: environment).fetch(
                executable: launcher, timeout: 2)
            XCTAssertEqual(snapshot.tracks.first?.primaryWindow?.usedPercent, 32)
            let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
            XCTAssertEqual(
                UsageDate.resetText(resetsAt: snapshot.tracks.first?.primaryWindow?.resetsAt, timeZone: zone),
                "11-18(周三) 23:26 重置")
        }
    }

    func testCLIEnvironmentIncludesDesktopRuntimePathsAndPreservesInheritedSettings() {
        let environment = CLIEnvironment.forExecutable(
            root.appendingPathComponent("codex"),
            inheriting: ["PATH": "/fixture/bin:/usr/bin:/fixture/bin", "SYNTHETIC_SETTING": "preserved"])
        let directories = environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        XCTAssertEqual(directories.first, root.path)
        XCTAssertEqual(directories.dropFirst().first, "/fixture/bin")
        XCTAssertTrue(directories.contains("/opt/homebrew/bin"))
        XCTAssertTrue(directories.contains("/usr/local/bin"))
        XCTAssertTrue(directories.contains("/bin"))
        XCTAssertEqual(directories.count, Set(directories).count)
        XCTAssertEqual(environment["SYNTHETIC_SETTING"], "preserved")
    }

    func testBalanceOnlySnapshotIsUsableWithoutAWeeklyWindowOrResetCards() throws {
        let data = Data(#"{"rateLimits":{"credits":{"hasCredits":true,"balance":"12345.75"}}}"#.utf8)
        let snapshot = try UsageSnapshotImporter.decode(data)
        let track = try XCTUnwrap(snapshot.tracks.first)
        XCTAssertNil(track.primaryWindow)
        XCTAssertNil(track.resetCount)
        XCTAssertEqual(track.balance?.amount, 12345.75)
        XCTAssertEqual(track.balance?.displayValue, "12,346")
    }

    func testBalanceReserveStaysFixedAcrossSpendingAndRestartsThenResetsAtMidnight() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let lastDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: today))
        func refresh(_ balance: Double, at date: Date) throws -> QuotaProviderSnapshot {
            let registry = PluginRegistry()
            registry.register(
                StubQuotaPlugin(id: BuiltinPluginID.codexQuota, name: "Codex") { _ in
                    QuotaProviderSnapshot(
                        pluginID: BuiltinPluginID.codexQuota,
                        name: "Codex",
                        tracks: [
                            QuotaTrack(
                                id: "default", name: "Codex",
                                balance: QuotaBalance(
                                    label: "Credits", amount: balance, supportsDailyReserve: true))
                        ],
                        observedAt: date, status: "实时读取", source: "codex-app-server")
                })
            let store = SessionStore(dataDirectory: root, registry: registry)
            let usage = try store.refreshUsage()
            return try XCTUnwrap(usage.provider(id: BuiltinPluginID.codexQuota))
        }
        let opening = try refresh(300.75, at: today)
        let plan = try XCTUnwrap(opening.balanceBudget(trackID: "default", through: lastDay, now: today))
        XCTAssertEqual(plan.reserve, 200.5)
        XCTAssertEqual(plan.reserveText, "今日至少留 201")
        XCTAssertEqual(plan.availableText, "今日还能用 100")

        let later = tomorrow.addingTimeInterval(-1)
        let spent = try refresh(245.5, at: later)
        let current = try XCTUnwrap(spent.balanceBudget(trackID: "default", through: lastDay, now: later))
        XCTAssertEqual(current.reserve, plan.reserve)
        XCTAssertEqual(current.remaining, 45)
        XCTAssertNil(spent.balanceBudget(trackID: "default", through: lastDay, now: tomorrow))
        let atTarget = try refresh(201, at: later)
        XCTAssertEqual(
            atTarget.balanceBudget(trackID: "default", through: lastDay, now: later)?.availableText,
            "已到今日安全线")

        let failingReg = PluginRegistry()
        failingReg.register(
            StubQuotaPlugin(id: BuiltinPluginID.codexQuota, name: "Codex") { _ in
                throw CodexRateLimitsError.timeout
            })
        let failingStore = SessionStore(dataDirectory: root, registry: failingReg)
        XCTAssertThrowsError(try failingStore.refreshUsage())
        let cached = try XCTUnwrap(failingStore.cachedUsage().provider(id: BuiltinPluginID.codexQuota))
        XCTAssertNil(cached.balanceBudget(trackID: "default", through: lastDay, now: later))

        let over = try refresh(192.5, at: later)
        XCTAssertEqual(
            over.balanceBudget(trackID: "default", through: lastDay, now: later)?.availableText,
            "今日已超出 8")

        let next = try refresh(192.5, at: tomorrow)
        XCTAssertEqual(
            next.balanceBudget(trackID: "default", through: lastDay, now: tomorrow)?.reserve, 96.25)
        XCTAssertEqual(next.balanceBudget(trackID: "default", through: tomorrow, now: tomorrow)?.reserve, 0)
        XCTAssertNil(next.balanceBudget(trackID: "default", through: today, now: tomorrow))
    }

    func testCodexBalanceIsSeparateFromCardsAndSurvivesCaching() throws {
        let response = """
            {"id":2,"result":{
              "rateLimits":{"credits":{"balance":99}},
              "rateLimitsByLimitId":{"codex":{"credits":{"balance":"128.3750","unlimited":false,"id":"PRIVATE"}}},
              "rateLimitResetCredits":{"availableCount":3,"credits":[{"expiresAt":1791520200}]}
            }}
            """.replacingOccurrences(of: "\n", with: "")
        let live = try CodexRateLimitsClient().fetch(executable: executable(response: response), timeout: 2)
        XCTAssertEqual(live.tracks.first?.balance?.amount, 128.375)
        XCTAssertEqual(live.tracks.first?.resetCount, 3)
        let cached = try HuantaiJSON.encoder().encode(live)
        XCTAssertFalse(String(decoding: cached, as: UTF8.self).contains("PRIVATE"))
        let restored = try HuantaiJSON.decoder().decode(QuotaProviderSnapshot.self, from: cached)
        XCTAssertEqual(restored.tracks.first?.balance, live.tracks.first?.balance)
        XCTAssertEqual(
            try UsageSnapshotImporter.decode(Data(response.utf8)).tracks.first?.balance?.amount,
            live.tracks.first?.balance?.amount)
    }

    func testCreditStatesDoNotHideWeeklyUsage() throws {
        func snapshot(_ credits: String) throws -> QuotaProviderSnapshot {
            let response = """
                {"rateLimits":{"credits":\(credits)},"rateLimitsByLimitId":{"codex":{
                  "secondary":{"usedPercent":12,"windowDurationMins":10080,"resetsAt":1791240000}
                }}}
                """
            return try UsageSnapshotImporter.decode(Data(response.utf8))
        }
        XCTAssertEqual(
            try snapshot(#"{"balance":0,"hasCredits":false}"#).tracks.first?.balance?.displayValue, "0")
        XCTAssertEqual(
            try snapshot(#"{"unlimited":true,"balance":null}"#).tracks.first?.balance?.displayValue, "不限量")
        for value in ["null", "false", "{}", #"{"balance":"NaN"}"#, #"{"balance":-1}"#] {
            let snap = try snapshot(value)
            XCTAssertNil(snap.tracks.first?.balance)
            XCTAssertEqual(snap.tracks.first?.primaryWindow?.usedPercent, 12)
        }
    }

    func testResetCreditExpirationKeepsNullUnknownAndIncompleteDetailsDistinct() throws {
        let response =
            #"{"id":2,"result":{"rateLimitResetCredits":{"availableCount":"5","credits":[{"id":"PRIVATE_CARD","title":"PRIVATE_TITLE","expiresAt":1791520200},{"expiresAt":null},{},{"expiresAt":-1}]}}}"#
        let snapshot = try CodexRateLimitsClient().fetch(
            executable: executable(response: response), timeout: 2)
        let track = try XCTUnwrap(snapshot.tracks.first)
        XCTAssertEqual(track.resetCount, 5)
        let credits = try XCTUnwrap(track.resetCredits)
        XCTAssertEqual(credits.count, 4)
        XCTAssertEqual(credits[0].expiresAt?.timeIntervalSince1970, 1_791_520_200)
        XCTAssertTrue(credits[0].expirationKnown)
        XCTAssertNil(credits[1].expiresAt)
        XCTAssertTrue(credits[1].expirationKnown)
        XCTAssertFalse(credits[2].expirationKnown)
        XCTAssertFalse(credits[3].expirationKnown)
        let encoded = try HuantaiJSON.encoder().encode(snapshot)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("PRIVATE_"))
        let decoded = try HuantaiJSON.decoder().decode(QuotaProviderSnapshot.self, from: encoded)
        XCTAssertEqual(decoded.tracks.first?.resetCredits, credits)
        XCTAssertEqual(decoded.tracks.first?.resetCount, 5)
        XCTAssertEqual(
            try XCTUnwrap(decoded.observedAt).timeIntervalSince1970,
            try XCTUnwrap(snapshot.observedAt).timeIntervalSince1970, accuracy: 0.001)
        let imported = try UsageSnapshotImporter.decode(Data(response.utf8))
        XCTAssertEqual(imported.tracks.first?.resetCredits, credits)
        let countOnly = #"{"id":2,"result":{"rateLimitResetCredits":{"availableCount":2,"credits":null}}}"#
        let count = try CodexRateLimitsClient().fetch(
            executable: executable(response: countOnly, excludeDetails: true), timeout: 2,
            includeResetCreditDetails: false)
        XCTAssertEqual(count.tracks.first?.resetCount, 2)
        XCTAssertNil(count.tracks.first?.resetCredits)
    }

    func testResetDateAndCardExpirationUseLocalDatesAndMinutePrecision() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-08T16:30:45Z"))
        XCTAssertEqual(UsageDate.resetText(resetsAt: date, timeZone: zone), "10-09(周五) 00:30 重置")
        XCTAssertEqual(
            UsageDate.resetText(resetsAt: date, timeZone: TimeZone(secondsFromGMT: 0)!), "10-08(周四) 16:30 重置")
        XCTAssertEqual(UsageDate.resetText(resetsAt: nil), "重置时间未连接")
        XCTAssertEqual(
            UsageDate.creditExpiryText(ResetCreditExpiry(expiresAt: date), timeZone: zone),
            "2026-10-09 00:30到期")
        XCTAssertEqual(UsageDate.creditExpiryText(ResetCreditExpiry()), "不过期")
        XCTAssertEqual(UsageDate.creditExpiryText(ResetCreditExpiry(expirationKnown: false)), "有效期未知")
    }

    func testAuthenticationRPCErrorReportsNumericCodeWithoutServiceMessage() throws {
        let response =
            "{\"id\":2,\"error\":{\"code\":-32000,\"message\":\"Authentication required SYNTHETIC_TOKEN_MUST_NOT_LEAK\"}}"
        let url = try executable(response: response)
        XCTAssertThrowsError(try CodexRateLimitsClient().fetch(executable: url, timeout: 2)) { error in
            XCTAssertEqual(error as? CodexRateLimitsError, .rpc(code: -32000, requiresLogin: true))
            XCTAssertTrue(error.localizedDescription.contains("-32000"))
            XCTAssertFalse(error.localizedDescription.contains("SYNTHETIC_TOKEN"))
        }
    }

    func testTokenRefreshRequestIsNotAnsweredOrAuthorized() throws {
        let url = try executable(
            response:
                "{\"id\":\"server-1\",\"method\":\"account/chatgptAuthTokens/refresh\",\"params\":{\"SYNTHETIC_TOKEN\":\"do-not-use\"}}"
        )
        XCTAssertThrowsError(try CodexRateLimitsClient().fetch(executable: url, timeout: 2)) { error in
            XCTAssertEqual(error as? CodexRateLimitsError, .unsupportedServerRequest(requiresLogin: true))
            XCTAssertFalse(error.localizedDescription.contains("SYNTHETIC_TOKEN"))
        }
    }

    func testAbsentWeeklyWindowAndNullCountStayUnavailable() throws {
        let response =
            "{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":20,\"windowDurationMins\":300,\"resetsAt\":1791240000},\"secondary\":null},\"rateLimitResetCredits\":null}}"
        let snapshot = try CodexRateLimitsClient().fetch(
            executable: executable(response: response), timeout: 2)
        XCTAssertNil(snapshot.tracks.first?.primaryWindow)
        XCTAssertNil(snapshot.tracks.first?.resetCount)
        XCTAssertEqual(snapshot.status, "Codex app-server 实时读取")
        XCTAssertEqual(snapshot.source, "codex-app-server")
    }

    func testFloatingPointExtremesAndNonpositiveResetsCannotBecomeWeeklyWindows() throws {
        let values = [("1e308", "48"), ("0", "48"), ("-1", "48"), ("1791240000", "1e308")]
        for (reset, used) in values {
            let response =
                "{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":null,\"secondary\":{\"usedPercent\":\(used),\"windowDurationMins\":10080,\"resetsAt\":\(reset)}},\"rateLimitResetCredits\":null}}"
            let snapshot = try CodexRateLimitsClient().fetch(
                executable: executable(response: response), timeout: 2)
            XCTAssertNil(snapshot.tracks.first?.primaryWindow)
            XCTAssertNil(snapshot.tracks.first?.resetCount)
        }
    }

    func testTimeoutStopsShortLivedProcess() throws {
        let url = try executable(response: "", delay: true)
        let start = ProcessInfo.processInfo.systemUptime
        XCTAssertThrowsError(try CodexRateLimitsClient().fetch(executable: url, timeout: 0.1)) { error in
            XCTAssertEqual(error as? CodexRateLimitsError, .timeout)
        }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1)
    }

    func testMissingExecutableAndInvalidTimeoutAreClearErrors() throws {
        XCTAssertThrowsError(
            try CodexRateLimitsClient().fetch(executable: root.appendingPathComponent("absent"))
        ) { error in
            XCTAssertEqual(error as? CodexRateLimitsError, .executableUnavailable)
        }
        XCTAssertThrowsError(try CodexRateLimitsClient().fetch(timeout: 0)) { error in
            XCTAssertEqual(error as? CodexRateLimitsError, .invalidTimeout)
        }
    }

    func testBrokenPipeAfterHandshakeReturnsErrorInsteadOfKillingProcess() throws {
        let url = root.appendingPathComponent("closes-stdin-early")
        let script = """
            #!/bin/sh
            IFS= read -r _
            printf '%s\\n' '{"id":1,"result":{"userAgent":"synthetic"}}'
            exec 0<&-
            exit 127
            """
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        for _ in 0..<10 {
            XCTAssertThrowsError(try CodexRateLimitsClient().fetch(executable: url, timeout: 2)) { error in
                guard let clientError = error as? CodexRateLimitsError else {
                    XCTFail("Unexpected error: \(error)")
                    return
                }
                switch clientError {
                case .transportFailed, .processExited: break
                default: XCTFail("Unexpected client error: \(clientError)")
                }
            }
        }
    }
}

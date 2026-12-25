import JavaScriptCore
import XCTest

@testable import HuantaiWeb

final class WebViewModelTests: XCTestCase {
    func testValidatedOpenURLAllowsOnlyConfiguredSchemesAndBlocksUnsafeURLs() throws {
        let allowedSchemes = ["https", "lark", "codex", "dsh", "orca", "alma"]
        let validInputs = [
            "lark://applink.feishu.cn/client/chat/open?openChatId=oc_fixture",
            "https://applink.feishu.cn/client/chat/open?openChatId=oc_fixture",
            "codex://threads/01234567-89ab-cdef-0123-456789abcdef",
            "dsh://open?session=session-fixture&dataDir=%2Ffixture%2Fdsh",
            "orca://open?workspace=folder%3Aabc-123&dataDir=%2Ffixture%2Forca",
            "alma://open?thread=thread-1",
        ]
        let invalidInputs = [
            "javascript:alert(1)",
            "data:text/html,<script>alert(1)</script>",
            "file:///etc/passwd",
            "vbscript:msgbox(1)",
            "blob:https://example.com/123",
            "unknown://open/item",
            "https://user:password@applink.feishu.cn/client/chat/open?openChatId=oc_fixture",
            "https://applink.feishu.cn:123/client/chat/open?openChatId=oc_fixture",
            "https://applink.feishu.cn/client/chat/open?openChatId=oc_fixture#fragment",
            "https://applink.feishu.cn/bad\nline",
        ]
        let environment = ProcessInfo.processInfo.environment
        let configuredNode = environment["DSH_NODE"].map { ($0 as NSString).expandingTildeInPath }
        let pathNodes = (environment["PATH"] ?? "").split(separator: ":").map {
            URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent("node").path
        }
        let candidates =
            [configuredNode].compactMap { $0 } + pathNodes
            + ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
        guard
            let node = candidates.first(where: {
                FileManager.default.isExecutableFile(atPath: $0)
            })
        else { throw XCTSkip("URL integration check needs an existing Node runtime; no installation") }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [
            "-e",
            WebAssets.modelJavascript
                + "\nconst {inputs,schemes}=JSON.parse(require('fs').readFileSync(0,'utf8'));process.stdout.write(JSON.stringify(inputs.map(v=>HuantaiViewModel.validatedOpenURL(v,schemes))));",
        ]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let payload = try JSONSerialization.data(withJSONObject: [
            "inputs": validInputs + invalidInputs,
            "schemes": allowedSchemes,
        ])
        try input.fileHandleForWriting.write(contentsOf: payload)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let decoded = try JSONDecoder().decode([String?].self, from: data)
        for index in validInputs.indices {
            XCTAssertNotNil(decoded[index], "Expected valid URL: \(validInputs[index])")
        }
        for offset in invalidInputs.indices {
            XCTAssertNil(
                decoded[validInputs.count + offset], "Expected rejected URL: \(invalidInputs[offset])")
        }
    }

    private func context() throws -> JSContext {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(WebAssets.modelJavascript)
        XCTAssertNil(context.exception)
        return context
    }

    private func call(_ name: String, in context: JSContext, arguments: [Any]) throws -> JSValue {
        let model = try XCTUnwrap(context.objectForKeyedSubscript("HuantaiViewModel"))
        let function = try XCTUnwrap(model.objectForKeyedSubscript(name))
        let result = try XCTUnwrap(function.call(withArguments: arguments))
        XCTAssertNil(context.exception)
        return result
    }

    private let fixtures: [[String: Any]] = [
        [
            "id": "a-early", "title": "修复菜单栏", "cwd": "/fixture/huantai", "source": "Botmux",
            "machine": "已配置远端", "lastAIReplyAt": "2026-10-05T12:00:00.123Z", "isFavorite": true,
        ],
        [
            "id": "z-late", "title": "整理 CLI", "cwd": "/fixture/cli", "source": "Codex",
            "machine": "本机", "lastAIReplyAt": "2026-10-05T12:00:00.789Z", "isFavorite": false,
        ],
        [
            "id": "no-reply", "title": "等待任务", "cwd": "/fixture/huantai", "source": "Codex",
            "machine": "已配置远端", "isFavorite": false,
        ],
    ]

    func testWeeklyResetCountdownTicksAndKeepsUnknownAndExpiredStatesExplicit() throws {
        let js = try context()
        let reset = "2026-10-08T12:00:00.000Z"
        let resetMilliseconds: Double = 1_791_460_800_000
        for (remaining, expected) in [
            (90061.0, "重置 1天 01:01:01"), (86400, "重置 1天 00:00:00"),
            (86399, "重置 23:59:59"), (0.1, "重置 00:00:01"),
            (0, "等待额度刷新"), (-1, "等待额度刷新"),
        ] {
            XCTAssertEqual(
                try call("resetCountdown", in: js, arguments: [reset, resetMilliseconds - remaining * 1000])
                    .toString(), expected)
        }
        XCTAssertEqual(try call("resetCountdown", in: js, arguments: [NSNull()]).toString(), "重置时间未连接")
        XCTAssertEqual(try call("resetCountdown", in: js, arguments: ["invalid-date"]).toString(), "重置时间未连接")
    }

    func testSourceMachineFavoriteAndQueryFiltersCombineWithoutMutatingIndex() throws {
        let js = try context()
        let filtered = try call(
            "filterSessions", in: js,
            arguments: [
                fixtures,
                [
                    "source": "Botmux", "machine": "已配置远端",
                    "favoritesOnly": true, "query": " HUANTAI ",
                ],
            ])
        let records = try XCTUnwrap(filtered.toArray() as? [[String: Any]])
        XCTAssertEqual(records.compactMap { $0["id"] as? String }, ["a-early"])
        let empty = try call(
            "filterSessions", in: js,
            arguments: [fixtures, ["source": "Botmux", "machine": "本机"]])
        XCTAssertTrue(try XCTUnwrap(empty.toArray()).isEmpty)
        XCTAssertEqual(fixtures.first?["id"] as? String, "a-early")
    }

    func testRecentAndFavoritePriorityKeepMillisecondOrderingAndMissingRepliesLast() throws {
        let js = try context()
        let recent = try call("filterSessions", in: js, arguments: [fixtures, ["sort": "recent"]])
        XCTAssertEqual(
            try XCTUnwrap(recent.toArray() as? [[String: Any]]).compactMap { $0["id"] as? String },
            ["z-late", "a-early", "no-reply"])
        let favorite = try call("filterSessions", in: js, arguments: [fixtures, ["sort": "favorite"]])
        XCTAssertEqual(
            try XCTUnwrap(favorite.toArray() as? [[String: Any]]).compactMap { $0["id"] as? String },
            ["a-early", "z-late", "no-reply"])
        let timestamp = try call("fullTimestamp", in: js, arguments: ["2026-10-05T12:00:00.789Z"])
        XCTAssertTrue(timestamp.toString().contains("2026-10-05T12:00:00.789Z"))
        XCTAssertEqual(try call("fullTimestamp", in: js, arguments: ["invalid-date"]).toString(), "暂无数据")
    }

    func testCompletedTasksAreHiddenByDefaultAndCanBeViewedAndRestoredIndependentlyOfFavorites() throws {
        let js = try context()
        var records = fixtures
        records[0]["isCompleted"] = true
        func ids(_ options: [String: Any]) throws -> [String] {
            try XCTUnwrap(
                call("filterSessions", in: js, arguments: [records, options]).toArray() as? [[String: Any]]
            )
            .compactMap { $0["id"] as? String }
        }
        XCTAssertEqual(try ids([:]), ["z-late", "no-reply"])
        XCTAssertTrue(try ids(["favoritesOnly": true]).isEmpty)
        XCTAssertEqual(try ids(["status": "completed", "favoritesOnly": true]), ["a-early"])
        XCTAssertEqual(try ids(["status": "all"]), ["z-late", "a-early", "no-reply"])
        records[0]["isCompleted"] = false
        XCTAssertEqual(try ids(["favoritesOnly": true]), ["a-early"])
    }

    func testFilterOptionsUseOnlyIndexedMetadataAndDeduplicate() throws {
        let js = try context()
        let values = try call("availableValues", in: js, arguments: [fixtures, "source"])
        XCTAssertEqual(Set(try XCTUnwrap(values.toArray() as? [String])), ["Codex", "Botmux"])
        let unknown = try call("availableValues", in: js, arguments: [[[String: Any]()], "machine"])
        XCTAssertEqual(unknown.toArray() as? [String], ["未知设备"])
    }

    func testUsageConnectionRowsRenderAllQuotaProvidersGenerically() throws {
        let js = try context()
        let disconnected = try call("usageConnectionRows", in: js, arguments: [[String: Any]()])
        let missing = try XCTUnwrap(disconnected.toArray() as? [[String]])
        XCTAssertTrue(missing.contains(["额度插件", "未连接任何额度插件"]))

        let multiProvider: [String: Any] = [
            "providers": [
                [
                    "pluginID": "codex-quota",
                    "name": "Codex",
                    "status": "Codex app-server 实时读取",
                    "observedAt": "2026-10-05T12:00:00.123Z",
                    "tracks": [["id": "default", "name": "Codex"]],
                ],
                [
                    "pluginID": "company-plan",
                    "name": "公司内部 Token Plan",
                    "status": "内部网关实时读取",
                    "observedAt": "2026-11-27T03:48:00.000Z",
                    "tracks": [
                        ["id": "pro", "name": "Pro 轨道"],
                        ["id": "fast", "name": "Fast 轨道"],
                    ],
                ],
            ]
        ]
        let result = try call("usageConnectionRows", in: js, arguments: [multiProvider])
        let rows = Dictionary(
            uniqueKeysWithValues: try XCTUnwrap(result.toArray() as? [[String]]).map { ($0[0], $0[1]) })
        XCTAssertEqual(rows["Codex 状态"], "Codex app-server 实时读取")
        XCTAssertTrue(try XCTUnwrap(rows["Codex 读取时间"]).contains("2026-10-05T12:00:00.123Z"))
        XCTAssertEqual(rows["公司内部 Token Plan 状态"], "内部网关实时读取")
        XCTAssertEqual(rows["公司内部 Token Plan 轨道"], "Pro 轨道 / Fast 轨道")
        XCTAssertEqual(rows["参考预算"], "用户自定参考节奏，非官方日限额")
    }

    func testBalanceValueFormatsAmountUnitAndUnlimited() throws {
        let js = try context()
        XCTAssertEqual(
            try call("balanceValue", in: js, arguments: [["amount": 12345.75, "unit": "积分"]]).toString(),
            "12,346 积分")
        XCTAssertEqual(
            try call("balanceValue", in: js, arguments: [["unlimited": true]]).toString(),
            "不限量")
        XCTAssertTrue(try call("balanceValue", in: js, arguments: [NSNull()]).isNull)
    }

    func testResetDateAndCardRowsKeepMissingMetadataAndCountIndependent() throws {
        let js = try context()
        XCTAssertEqual(
            try call("resetDate", in: js, arguments: ["2026-10-09T12:30:00"]).toString(), "10-9(周五)重置")
        XCTAssertEqual(try call("resetDate", in: js, arguments: [NSNull()]).toString(), "重置时间未连接")
        let track: [String: Any] = [
            "resetCount": 5,
            "resetCredits": [
                ["expirationKnown": true, "expiresAt": "2026-10-09T12:30:45"],
                ["expirationKnown": true, "expiresAt": NSNull()],
                ["expirationKnown": false],
            ],
        ]
        XCTAssertEqual(
            try call("resetCreditRows", in: js, arguments: [track]).toArray() as? [String],
            [
                "重置卡 5 张", "第1张 · 2026-10-09 12:30到期", "第2张 · 不过期", "第3张 · 有效期未知",
                "另有 2 张，明细暂未返回",
            ])
        XCTAssertEqual(
            try call("resetCreditRows", in: js, arguments: [["resetCount": 0]]).toArray() as? [String],
            ["重置卡 0 张"])
        XCTAssertEqual(
            try call("resetCreditRows", in: js, arguments: [["resetCount": 2]]).toArray() as? [String],
            ["重置卡 2 张", "有效期暂未返回"])
        XCTAssertEqual(
            try call("resetCreditRows", in: js, arguments: [[String: Any]()]).toArray() as? [String],
            [])
    }
}

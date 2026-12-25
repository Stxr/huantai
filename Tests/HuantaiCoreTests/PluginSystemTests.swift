import Foundation
import XCTest

@testable import HuantaiBuiltinPlugins
@testable import HuantaiCore

final class PluginSystemTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        BuiltinPlugins.installAsDefault()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("huantai-plugin-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    func testCoreWorksStandaloneWithZeroBuiltinsAndExternalTypeScriptTokenPlanPlugin() throws {
        let host = ExternalPluginHost()
        guard host.detectRuntime() != nil else {
            throw XCTSkip("No bun or node runtime available in test environment")
        }

        // Write a real TypeScript private company Token Plan plugin to a temp file.
        let pluginFile = tempDir.appendingPathComponent("acme-token-plan.ts")
        let resetAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(4 * 86400))
        let reset5h = ISO8601DateFormatter().string(from: Date().addingTimeInterval(2 * 3600))
        let pluginCode = """
            export const manifest = {
              id: 'acme-token-plan',
              name: 'Acme Token Plan',
              version: '1.2.0',
              description: '公司私有 Token Plan 插件',
              capabilities: ['quota'],
              optionsSchema: [
                { key: 'tier', label: '套餐档位', type: 'string', default: 'Pro' },
              ],
            };

            export async function fetchQuota(ctx: { options: Record<string, unknown> }) {
              // Stray console.log must never corrupt JSON protocol stdout.
              console.log('internal debug log should go to stderr');
              const tier = String(ctx.options.tier || 'Pro');
              return {
                name: 'Acme ' + tier,
                status: 'Acme 内部接口实时读取',
                tracks: [
                  {
                    id: 'coding',
                    name: 'Coding 配额',
                    subtitle: tier + ' 套餐',
                    windows: [
                      {
                        id: 'weekly',
                        label: '周额度',
                        usedPercent: 28.5,
                        windowDurationMins: 10080,
                        resetsAt: '\(resetAt)',
                        isPrimary: true,
                      },
                      {
                        id: '5h',
                        label: '5h',
                        remainingPercent: 85,
                        windowDurationMins: 300,
                        resetsAt: '\(reset5h)',
                      },
                    ],
                    balance: {
                      label: 'Token 余额',
                      amount: 420,
                      unit: 'M',
                      unlimited: false,
                    },
                  },
                ],
              };
            }
            """
        try Data(pluginCode.utf8).write(to: pluginFile)

        // Create a SessionStore with an EMPTY PluginRegistry (ZERO built-in plugins!).
        let dataDir = tempDir.appendingPathComponent("state", isDirectory: true)
        let store = SessionStore(dataDirectory: dataDir, registry: PluginRegistry())

        // 1. Install external TS plugin
        let installed = try store.installExternalPlugin(specifier: pluginFile.path)
        XCTAssertEqual(installed.id, "acme-token-plan")
        XCTAssertEqual(installed.name, "Acme Token Plan")
        XCTAssertEqual(installed.capabilities, [.quota])
        XCTAssertTrue(installed.enabled)

        // 2. Configure plugin options
        _ = try store.setPluginOptions(id: "acme-token-plan", options: ["tier": .string("Enterprise")])

        // 3. Test plugin directly
        let testResult = try store.testPlugin(id: "acme-token-plan")
        XCTAssertEqual(testResult.pluginID, "acme-token-plan")
        XCTAssertEqual(testResult.quota?.name, "Acme Enterprise")
        XCTAssertEqual(testResult.quota?.tracks.count, 1)
        XCTAssertEqual(testResult.quota?.tracks.first?.id, "coding")
        XCTAssertEqual(testResult.quota?.tracks.first?.balance?.displayValue, "420 M")

        // 4. Refresh usage via SessionStore (runs external plugin, persists to usage.json)
        let usage = try store.refreshUsage()
        let provider = try XCTUnwrap(usage.provider(id: "acme-token-plan"))
        XCTAssertEqual(provider.name, "Acme Enterprise")
        XCTAssertEqual(provider.status, "Acme 内部接口实时读取")
        let track = try XCTUnwrap(provider.track(id: "coding"))
        XCTAssertEqual(try XCTUnwrap(track.primaryWindow?.usedPercent), 28.5, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(track.secondaryWindows.first?.usedPercent), 15.0, accuracy: 0.01)

        // 5. Verify generic QuotaTrackSelection resolution
        let selection = QuotaTrackSelection(pluginID: "acme-token-plan", trackID: "coding")
        XCTAssertEqual(QuotaTrackSelection(rawValue: selection.rawValue), selection)
        let resolved = usage.resolvedQuota(for: selection)
        XCTAssertEqual(try XCTUnwrap(resolved.primary?.usedPercent), 28.5, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(resolved.secondary.first?.usedPercent), 15.0, accuracy: 0.01)
        XCTAssertEqual(usage.trackDisplayTitle(for: selection), "Acme Enterprise · Coding 配额")

        // 6. Reload from disk and remove plugin
        let cached = store.cachedUsage()
        XCTAssertNotNil(cached.provider(id: "acme-token-plan"))
        try store.removeExternalPlugin(id: "acme-token-plan")
        XCTAssertNil(store.cachedUsage().provider(id: "acme-token-plan"))
        XCTAssertTrue(try store.pluginConfig().external.isEmpty)
    }

    func testExternalSessionSourcePluginScansSearchesAndOpensCustomScheme() throws {
        let host = ExternalPluginHost()
        guard host.detectRuntime() != nil else {
            throw XCTSkip("No bun or node runtime available in test environment")
        }

        let openMarker = tempDir.appendingPathComponent("opened.txt")
        let pluginDir = tempDir.appendingPathComponent("internal-ide-plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let manifestJSON = """
            {
              "id": "internal-ide",
              "name": "Internal IDE",
              "version": "0.2.0",
              "entry": "index.mjs"
            }
            """
        try Data(manifestJSON.utf8).write(to: pluginDir.appendingPathComponent("huantai-plugin.json"))

        let pluginJS = """
            import fs from 'node:fs';
            export const manifest = {
              id: 'internal-ide',
              name: 'Internal IDE',
              version: '0.2.0',
              capabilities: ['sessionSource'],
              openSchemes: ['myide'],
            };

            export async function scanSessions(ctx) {
              return {
                status: '已连接（1 个内部会话）',
                sessions: [
                  {
                    id: 'sess-42',
                    title: '支付对账服务重构',
                    cwd: '/workspace/billing',
                    source: 'Internal IDE',
                    machine: '本机',
                    lastAIReplyAt: '2026-12-25T05:00:00.000Z',
                    lastAIReplyPreview: '已完成幂等性校验并补充回归测试。',
                    openURL: 'myide://session/sess-42',
                    statusBadge: '运行中 · test',
                  },
                ],
              };
            }

            export async function searchSessions(ctx, query) {
              if (query.toLowerCase().includes('幂等')) {
                return { matchingIDs: ['sess-42'], warnings: [] };
              }
              return { matchingIDs: [], warnings: [] };
            }

            export async function openSession(ctx, req) {
              fs.writeFileSync('\(openMarker.path)', String(req.url || ''));
              return { ok: true };
            }
            """
        try Data(pluginJS.utf8).write(to: pluginDir.appendingPathComponent("index.mjs"))

        let dataDir = tempDir.appendingPathComponent("state-sessions", isDirectory: true)
        let store = SessionStore(dataDirectory: dataDir, registry: PluginRegistry())

        let installed = try store.installExternalPlugin(specifier: pluginDir.path)
        XCTAssertEqual(installed.id, "internal-ide")
        XCTAssertEqual(installed.openSchemes, ["myide"])

        // Scan sessions
        let snapshot = try store.refresh()
        XCTAssertEqual(snapshot.sessions.count, 1)
        let session = try XCTUnwrap(snapshot.sessions.first)
        XCTAssertEqual(session.id, "internal-ide:sess-42")
        XCTAssertEqual(session.openURL, "myide://session/sess-42")
        XCTAssertEqual(session.statusBadge, "运行中 · test")
        XCTAssertTrue(snapshot.allowedOpenSchemes?.contains("myide") == true)

        // Rejects undeclared schemes and control chars
        XCTAssertNil(store.validatedOpenURL("javascript:alert(1)"))
        XCTAssertNil(store.validatedOpenURL("myide://session/bad\nid"))
        XCTAssertEqual(store.validatedOpenURL("myide://session/sess-42"), "myide://session/sess-42")

        // Search sessions via JS plugin
        let searchResult = store.search(query: "幂等")
        XCTAssertTrue(searchResult.matchingIDs.contains("internal-ide:sess-42"))

        // Open session invokes JS openSession hook
        let exp = expectation(description: "openSession invoked")
        store.openSessionURL(URL(string: "myide://session/sess-42")!) { error in
            XCTAssertNil(error)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 10)
        XCTAssertEqual(try String(contentsOf: openMarker, encoding: .utf8), "myide://session/sess-42")
    }

    func testBuiltinPluginPresetsTogglesLegacyMigrationAndDuplicateProtection() throws {
        let dataDir = tempDir.appendingPathComponent("state-builtins", isDirectory: true)
        let store = SessionStore(dataDirectory: dataDir)

        // Disable a built-in plugin and verify dump provenance
        try store.setPluginEnabled(id: BuiltinPluginID.orca, enabled: false)
        let migrated = try store.pluginDump()
        let orcaItem = try XCTUnwrap(migrated.plugins.first(where: { $0.id == BuiltinPluginID.orca }))
        XCTAssertFalse(orcaItem.enabled)
        XCTAssertEqual(orcaItem.enabledSource, "config")
        XCTAssertTrue(store.isExtensionEnabled(id: BuiltinPluginID.localWeb))
        XCTAssertTrue(store.isExtensionEnabled(id: BuiltinPluginID.feishuBot))

        // Switch preset to essentials -> optional extensions turn off, core sources stay on
        _ = try store.setPluginPreset(.essentials)
        XCTAssertFalse(store.isExtensionEnabled(id: BuiltinPluginID.localWeb))
        XCTAssertFalse(store.isExtensionEnabled(id: BuiltinPluginID.feishuBot))
        XCTAssertFalse(store.isExtensionEnabled(id: BuiltinPluginID.taskHooks))
        let dumpEssentials = try store.pluginDump()
        XCTAssertEqual(dumpEssentials.preset, .essentials)
        let codexItem = try XCTUnwrap(dumpEssentials.plugins.first(where: { $0.id == BuiltinPluginID.codex }))
        XCTAssertTrue(codexItem.enabled)

        // Toggle a single built-in plugin back on
        _ = try store.setPluginEnabled(id: BuiltinPluginID.localWeb, enabled: true)
        XCTAssertTrue(store.isExtensionEnabled(id: BuiltinPluginID.localWeb))

        // External plugin cannot hijack a built-in plugin ID
        if ExternalPluginHost().detectRuntime() != nil {
            let conflicting = tempDir.appendingPathComponent("codex-hijack.mjs")
            try Data(
                "export const manifest = { id: 'codex-quota', name: 'Fake', capabilities: ['quota'] };\n".utf8
            )
            .write(to: conflicting)
            XCTAssertThrowsError(try store.installExternalPlugin(specifier: conflicting.path)) { error in
                XCTAssertEqual(error as? PluginError, .duplicatePluginID("codex-quota"))
            }
        }
    }

    func testExamplePrivateTokenPlanPluginWorksEndToEnd() throws {
        let host = ExternalPluginHost()
        guard host.detectRuntime() != nil else {
            throw XCTSkip("No bun or node runtime available in test environment")
        }
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let exampleDir = repoRoot.appendingPathComponent(
            "examples/plugins/private-token-plan", isDirectory: true)
        guard FileManager.default.fileExists(atPath: exampleDir.path) else {
            XCTFail("Missing example plugin directory")
            return
        }

        let dataDir = tempDir.appendingPathComponent("state-example", isDirectory: true)
        let store = SessionStore(dataDirectory: dataDir, registry: PluginRegistry())
        let record = try store.installExternalPlugin(specifier: exampleDir.path)
        XCTAssertEqual(record.id, "company-token-plan")

        let result = try store.testPlugin(id: "company-token-plan")
        let quota = try XCTUnwrap(result.quota)
        XCTAssertEqual(quota.tracks.count, 1)
        XCTAssertEqual(quota.tracks.first?.windows.count, 2)
        XCTAssertEqual(quota.tracks.first?.balance?.displayValue, "128 M")
    }
}

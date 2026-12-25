import Foundation
import HuantaiCore

/// Built-in quota plugin reading official Codex CLI rate limits, Credits balance, and reset cards.
public struct CodexQuotaPlugin: QuotaProviderPlugin {
    public let manifest = PluginManifest(
        id: BuiltinPluginID.codexQuota,
        name: "Codex",
        version: "1.0.0",
        description: "通过本机已登录的 Codex CLI 读取周额度、Credits 余额与重置卡",
        origin: .builtin,
        capabilities: [.quota],
        defaultEnabledInEssentials: true,
        defaultEnabledInAll: true,
        symbol: "terminal")

    public init() {}

    public func fetchQuota(context: PluginContext) throws -> QuotaProviderSnapshot {
        try CodexRateLimitsClient(environment: context.environment).fetch()
    }

    public func importOfflineSnapshot(from data: Data, importedAt: Date) throws -> QuotaProviderSnapshot? {
        try UsageSnapshotImporter.decode(data, importedAt: importedAt)
    }
}

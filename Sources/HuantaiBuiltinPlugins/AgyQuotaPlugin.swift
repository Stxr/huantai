import Foundation
import HuantaiCore

/// Built-in quota plugin reading Antigravity CLI (`agy`) weekly and 5-hour model group quotas.
public struct AgyQuotaPlugin: QuotaProviderPlugin {
    public let manifest = PluginManifest(
        id: BuiltinPluginID.agyQuota,
        name: "AGY",
        version: "1.0.0",
        description: "通过本机已登录的 agy CLI 读取 Gemini 与 Claude & GPT 模型组额度",
        origin: .builtin,
        capabilities: [.quota],
        defaultEnabledInEssentials: true,
        defaultEnabledInAll: true,
        symbol: "sparkles")

    public init() {}

    public func fetchQuota(context: PluginContext) throws -> QuotaProviderSnapshot {
        try AgyQuotaClient(environment: context.environment).fetch()
    }
}

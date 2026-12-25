import Foundation

/// Generic per-session token usage metrics reported by any session source plugin.
public struct SessionTokenUsage: Codable, Sendable, Equatable {
    public var totalTokens: Int?
    public var contextTokens: Int?
    public var contextWindow: Int?
    public var measuredAt: String?
    public var compacted: Bool

    public init(
        totalTokens: Int? = nil,
        contextTokens: Int? = nil,
        contextWindow: Int? = nil,
        measuredAt: String? = nil,
        compacted: Bool = false
    ) {
        self.totalTokens = totalTokens
        self.contextTokens = contextTokens
        self.contextWindow = contextWindow
        self.measuredAt = measuredAt
        self.compacted = compacted
    }

    public var percent: Double? {
        guard let contextTokens, let contextWindow, contextWindow > 0 else { return nil }
        return Double(contextTokens) / Double(contextWindow) * 100
    }

    public var compactTotal: String { totalTokens.map(Self.format) ?? "—" }

    public var compactContext: String {
        compacted
            ? "↻" : (contextTokens.map(Self.format) ?? "—") + " / " + (contextWindow.map(Self.format) ?? "—")
    }

    public var summary: String {
        "累计 \(totalTokens.map(String.init) ?? "未知") token（含缓存输入）；"
            + (compacted ? "上下文压缩后待更新" : "上下文约 \(compactContext)")
            + "。上下文为最近一次请求的输入，包含系统提示、历史、工具结果和缓存；采样：\(measuredAt ?? "未知")。"
    }

    private static func format(_ value: Int) -> String {
        if value >= 1_000_000 { return String(format: "%.2fM", Double(value) / 1_000_000) }
        if value >= 1000 { return String(format: "%.1fK", Double(value) / 1000) }
        return String(value)
    }
}

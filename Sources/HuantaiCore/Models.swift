import Foundation

public struct SessionRecord: Codable, Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var cwd: String
    public var source: String
    public var machine: String
    public var lastAIReplyAt: Date?
    public var lastAIReplyPreview: String?
    public var isFavorite: Bool
    public var isCompleted: Bool
    public var openURL: String?
    public var openUnavailableReason: String?
    public var tokenUsage: SessionTokenUsage?

    public init(
        id: String, title: String, cwd: String, source: String, machine: String,
        lastAIReplyAt: Date? = nil, lastAIReplyPreview: String? = nil, isFavorite: Bool = false,
        isCompleted: Bool = false,
        openURL: String? = nil,
        openUnavailableReason: String? = nil, tokenUsage: SessionTokenUsage? = nil
    ) {
        self.tokenUsage = tokenUsage
        self.id = id
        self.title = title
        self.cwd = cwd
        self.source = source
        self.machine = machine
        self.lastAIReplyAt = lastAIReplyAt
        self.lastAIReplyPreview = lastAIReplyPreview
        self.isFavorite = isFavorite
        self.isCompleted = isCompleted
        self.openURL = openURL
        self.openUnavailableReason = openUnavailableReason
    }

    public var nativeSessionID: String {
        id.hasPrefix("remote:") ? String(id.split(separator: ":").last ?? "") : id
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, cwd, source, machine, lastAIReplyAt, lastAIReplyPreview, isFavorite, isCompleted,
            openURL,
            openUnavailableReason, tokenUsage
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tokenUsage = try values.decodeIfPresent(SessionTokenUsage.self, forKey: .tokenUsage)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        cwd = try values.decode(String.self, forKey: .cwd)
        source = try values.decode(String.self, forKey: .source)
        machine = try values.decode(String.self, forKey: .machine)
        lastAIReplyAt = try values.decodeIfPresent(Date.self, forKey: .lastAIReplyAt)
        lastAIReplyPreview = try values.decodeIfPresent(String.self, forKey: .lastAIReplyPreview)
        isFavorite = try values.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isCompleted = try values.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        openURL = try values.decodeIfPresent(String.self, forKey: .openURL)
        openUnavailableReason = try values.decodeIfPresent(String.self, forKey: .openUnavailableReason)
    }
}

public struct SourceStatus: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var status: String
    public init(id: String, name: String, status: String) {
        self.id = id
        self.name = name
        self.status = status
    }
}

public struct UsageWindow: Codable, Sendable, Equatable {
    public var usedPercent: Double
    public var windowDurationMins: Int
    public var resetsAt: Date
    public init(usedPercent: Double, windowDurationMins: Int, resetsAt: Date) {
        self.usedPercent = usedPercent
        self.windowDurationMins = windowDurationMins
        self.resetsAt = resetsAt
    }
}

public struct AgyUsageGroup: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var weekly: UsageWindow?
    public var fiveHour: UsageWindow?

    public init(id: String, name: String, weekly: UsageWindow? = nil, fiveHour: UsageWindow? = nil) {
        self.id = id
        self.name = name
        self.weekly = weekly
        self.fiveHour = fiveHour
    }

    public var displayName: String {
        switch id {
        case "gemini": return "Gemini"
        case "claude-gpt": return "Claude & GPT"
        default: return name
        }
    }
}

public struct AgyUsageSummary: Codable, Sendable, Equatable {
    public var groups: [AgyUsageGroup]
    public var observedAt: Date?
    public var status: String
    public var source: String?

    public init(
        groups: [AgyUsageGroup] = [], observedAt: Date? = nil,
        status: String = "未连接 AGY 额度", source: String? = nil
    ) {
        self.groups = groups
        self.observedAt = observedAt
        self.status = status
        self.source = source
    }

    public func group(id: String) -> AgyUsageGroup? {
        groups.first(where: { $0.id == id })
    }
}

public enum QuotaTrackingSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case codex
    case agyGemini
    case agyClaudeGPT

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .codex: return "Codex"
        case .agyGemini: return "AGY · Gemini"
        case .agyClaudeGPT: return "AGY · Claude & GPT"
        }
    }

    public var subtitle: String {
        switch self {
        case .codex: return "跟踪 Codex 周额度与每日建议"
        case .agyGemini: return "跟踪 AGY Gemini 模型组周额度"
        case .agyClaudeGPT: return "跟踪 AGY Claude & GPT 模型组周额度"
        }
    }

    public var agyGroupID: String? {
        switch self {
        case .codex: return nil
        case .agyGemini: return "gemini"
        case .agyClaudeGPT: return "claude-gpt"
        }
    }
}

public struct UsageSummary: Codable, Sendable, Equatable {
    public var weekly: UsageWindow?
    public var credits: CodexCredits?
    var creditsOpeningBalance: Double?
    var creditsRefreshFailed: Bool?
    public var resetCount: Int?
    public var resetCredits: [ResetCreditExpiry]?
    public var observedAt: Date?
    public var status: String
    public var source: String?
    public var agy: AgyUsageSummary?
    public init(
        weekly: UsageWindow? = nil, credits: CodexCredits? = nil, resetCount: Int? = nil,
        resetCredits: [ResetCreditExpiry]? = nil, observedAt: Date? = nil,
        status: String = "未连接用量来源", source: String? = nil, agy: AgyUsageSummary? = nil
    ) {
        self.weekly = weekly
        self.credits = credits
        self.resetCount = resetCount
        self.resetCredits = resetCredits
        self.observedAt = observedAt
        self.status = status
        self.source = source
        self.agy = agy
    }

    public func resolvedQuota(for target: QuotaTrackingSource) -> (
        weekly: UsageWindow?, fiveHour: UsageWindow?, status: String
    ) {
        switch target {
        case .codex:
            return (weekly, nil, status)
        case .agyGemini, .agyClaudeGPT:
            let group = target.agyGroupID.flatMap { agy?.group(id: $0) }
            return (group?.weekly, group?.fiveHour, agy?.status ?? "未连接 AGY 额度")
        }
    }
}

/// Only expiration metadata; never a credit identifier, title or account identity.
public struct ResetCreditExpiry: Codable, Sendable, Equatable {
    public var expiresAt: Date?
    public var expirationKnown: Bool
    public init(expiresAt: Date? = nil, expirationKnown: Bool = true) {
        self.expiresAt = expiresAt
        self.expirationKnown = expirationKnown
    }
}

public struct IndexSnapshot: Codable, Sendable, Equatable {
    public var sessions: [SessionRecord]
    public var usage: UsageSummary
    public var sources: [SourceStatus]
    public var updatedAt: Date
    public var scan: ScanDiagnostics?
    public init(
        sessions: [SessionRecord], usage: UsageSummary, sources: [SourceStatus], updatedAt: Date,
        scan: ScanDiagnostics? = nil
    ) {
        self.sessions = sessions
        self.usage = usage
        self.sources = sources
        self.updatedAt = updatedAt
        self.scan = scan
    }
    public func filteredSessions(
        query: String = "", favoritesOnly: Bool = false, includeCompleted: Bool = false
    ) -> [SessionRecord] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return sessions.filter {
            (includeCompleted || !$0.isCompleted) && (!favoritesOnly || $0.isFavorite)
                && (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term)
                    || $0.cwd.localizedCaseInsensitiveContains(term))
        }.sorted(by: SessionRecord.aiReplyOrder)
    }
}

public struct ScanDiagnostics: Codable, Sendable, Equatable {
    public var durationMilliseconds: Double = 0
    public var unchangedFiles: Int = 0
    public var fullReadFiles: Int = 0
    public var appendedFiles: Int = 0
    public var bytesRead: UInt64 = 0
    public init() {}
}

extension SessionRecord {
    /// AI reply dates take precedence; missing replies are last. IDs make ties deterministic.
    public static func aiReplyOrder(_ lhs: SessionRecord, _ rhs: SessionRecord) -> Bool {
        switch (lhs.lastAIReplyAt, rhs.lastAIReplyAt) {
        case (let left?, let right?) where left != right: return left > right
        case (_?, nil): return true
        case (nil, _?): return false
        default: return lhs.id < rhs.id
        }
    }
}

public struct RemoteTarget: Codable, Identifiable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var host: String
    public var sessionRoot: String
    public var botmuxRoot: String?
    public var botmuxEnabled: Bool
    public init(
        id: String, name: String, host: String, sessionRoot: String = "~/.codex", botmuxRoot: String? = nil,
        botmuxEnabled: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.sessionRoot = sessionRoot
        self.botmuxRoot = botmuxRoot
        self.botmuxEnabled = botmuxEnabled ?? (botmuxRoot != nil)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, host, sessionRoot, botmuxRoot, botmuxEnabled
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        host = try values.decode(String.self, forKey: .host)
        sessionRoot = try values.decode(String.self, forKey: .sessionRoot)
        botmuxRoot = try values.decodeIfPresent(String.self, forKey: .botmuxRoot)
        // Existing saved targets previously always read Botmux, including its default directory.
        botmuxEnabled = try values.decodeIfPresent(Bool.self, forKey: .botmuxEnabled) ?? true
    }
}

public enum SessionSource: String, CaseIterable, Sendable {
    case codex, deepSeekHarness, orca

    public var title: String {
        switch self {
        case .codex: return "Codex"
        case .deepSeekHarness: return "DeepSeek Harness"
        case .orca: return "Orca"
        }
    }
}

public struct StoreConfiguration: Codable, Sendable, Equatable {
    public var remoteTargets: [RemoteTarget]
    public var codexEnabled: Bool
    public var deepSeekHarnessEnabled: Bool
    public var orcaEnabled: Bool
    public var codexHome: String?
    public var deepSeekHarnessHome: String?
    public var orcaHome: String?
    public init(
        remoteTargets: [RemoteTarget] = [], codexEnabled: Bool = true,
        deepSeekHarnessEnabled: Bool = true, orcaEnabled: Bool = true,
        codexHome: String? = nil, deepSeekHarnessHome: String? = nil, orcaHome: String? = nil
    ) {
        self.remoteTargets = remoteTargets
        self.codexEnabled = codexEnabled
        self.deepSeekHarnessEnabled = deepSeekHarnessEnabled
        self.orcaEnabled = orcaEnabled
        self.codexHome = codexHome
        self.deepSeekHarnessHome = deepSeekHarnessHome
        self.orcaHome = orcaHome
    }

    private enum CodingKeys: String, CodingKey {
        case remoteTargets, codexEnabled, deepSeekHarnessEnabled, orcaEnabled,
            codexHome, deepSeekHarnessHome, orcaHome
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        remoteTargets = try values.decodeIfPresent([RemoteTarget].self, forKey: .remoteTargets) ?? []
        codexEnabled = try values.decodeIfPresent(Bool.self, forKey: .codexEnabled) ?? true
        deepSeekHarnessEnabled =
            try values.decodeIfPresent(Bool.self, forKey: .deepSeekHarnessEnabled) ?? true
        orcaEnabled = try values.decodeIfPresent(Bool.self, forKey: .orcaEnabled) ?? true
        codexHome = try values.decodeIfPresent(String.self, forKey: .codexHome)
        deepSeekHarnessHome = try values.decodeIfPresent(String.self, forKey: .deepSeekHarnessHome)
        orcaHome = try values.decodeIfPresent(String.self, forKey: .orcaHome)
    }
}

public enum HuantaiError: LocalizedError {
    case invalidConfiguration(String)
    case sourceUnavailable(String)
    case sessionNotFound
    case invalidOpenURL
    case openUnavailable
    case invalidUsageSnapshot

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let reason), .sourceUnavailable(let reason): return reason
        case .sessionNotFound: return "未找到指定会话；请先刷新索引。"
        case .invalidOpenURL: return "打开链接仅接受已支持的 Codex、飞书聊天/话题链接、DeepSeek Harness 或 Orca 会话/应用入口。"
        case .openUnavailable: return "该会话尚无已核验的打开链接。"
        case .invalidUsageSnapshot: return "用量快照无有效周窗口；需要官方 usedPercent、10080 分钟窗口及秒级 resetsAt。"
        }
    }
}

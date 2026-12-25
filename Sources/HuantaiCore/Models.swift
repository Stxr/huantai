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
    public var statusBadge: String?
    public var statusDetail: String?

    public init(
        id: String,
        title: String,
        cwd: String,
        source: String,
        machine: String,
        lastAIReplyAt: Date? = nil,
        lastAIReplyPreview: String? = nil,
        isFavorite: Bool = false,
        isCompleted: Bool = false,
        openURL: String? = nil,
        openUnavailableReason: String? = nil,
        tokenUsage: SessionTokenUsage? = nil,
        statusBadge: String? = nil,
        statusDetail: String? = nil
    ) {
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
        self.tokenUsage = tokenUsage
        self.statusBadge = statusBadge
        self.statusDetail = statusDetail
    }

    /// Underlying session identifier without plugin namespace prefixes (e.g. "plugin:abc" -> "abc").
    public var nativeSessionID: String {
        if let lastColon = id.lastIndex(of: ":") {
            let suffix = String(id[id.index(after: lastColon)...])
            if !suffix.isEmpty { return suffix }
        }
        return id
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, cwd, source, machine, lastAIReplyAt, lastAIReplyPreview, isFavorite, isCompleted,
            openURL, openUnavailableReason, tokenUsage, statusBadge, statusDetail
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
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
        tokenUsage = try values.decodeIfPresent(SessionTokenUsage.self, forKey: .tokenUsage)
        statusBadge = try values.decodeIfPresent(String.self, forKey: .statusBadge)
        statusDetail = try values.decodeIfPresent(String.self, forKey: .statusDetail)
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

/// Only expiration metadata; never a credit identifier, title or account identity.
public struct ResetCreditExpiry: Codable, Sendable, Equatable {
    public var expiresAt: Date?
    public var expirationKnown: Bool

    public init(expiresAt: Date? = nil, expirationKnown: Bool = true) {
        self.expiresAt = expiresAt
        self.expirationKnown = expirationKnown
    }
}

/// Pure plugin-driven quota summary aggregating snapshots from all active quota / token-plan plugins.
public struct UsageSummary: Codable, Sendable, Equatable {
    public var providers: [QuotaProviderSnapshot]

    public init(providers: [QuotaProviderSnapshot] = []) {
        self.providers = providers
    }

    public func provider(id: String) -> QuotaProviderSnapshot? {
        providers.first(where: { $0.pluginID == id })
    }

    public func resolvedQuota(for selection: QuotaTrackSelection) -> (
        primary: QuotaWindow?, secondary: [QuotaWindow], track: QuotaTrack?,
        provider: QuotaProviderSnapshot?, status: String
    ) {
        if let provider = provider(id: selection.pluginID) {
            let track =
                provider.track(id: selection.trackID)
                ?? (selection.trackID == "default" ? provider.tracks.first : nil)
            return (
                track?.primaryWindow,
                track?.secondaryWindows ?? [],
                track,
                provider,
                provider.status
            )
        }
        return (nil, [], nil, nil, "未连接额度插件：\(selection.pluginID)")
    }

    public func trackDisplayTitle(for selection: QuotaTrackSelection) -> String {
        if let provider = provider(id: selection.pluginID) {
            if let track = provider.track(id: selection.trackID) {
                if provider.tracks.count <= 1 && (track.id == "default" || track.name == provider.name) {
                    return provider.name
                }
                return "\(provider.name) · \(track.name)"
            }
            return provider.name
        }
        return "\(selection.pluginID) · \(selection.trackID)"
    }

    /// Returns reset-card metadata from the given provider (or the first provider reporting reset cards).
    public func resetCardSummary(preferredProviderID: String? = nil) -> (
        count: Int?, credits: [ResetCreditExpiry]?
    ) {
        if let preferredProviderID,
            let track = provider(id: preferredProviderID)?.tracks.first(where: { $0.resetCount != nil })
        {
            return (track.resetCount, track.resetCredits)
        }
        for provider in providers {
            if let track = provider.tracks.first(where: { $0.resetCount != nil }) {
                return (track.resetCount, track.resetCredits)
            }
        }
        return (nil, nil)
    }

    public var hasAnyDailyReserveBalance: Bool {
        providers.contains { provider in
            provider.tracks.contains { $0.balance?.supportsDailyReserve == true }
        }
    }
}

public struct IndexSnapshot: Codable, Sendable, Equatable {
    public var sessions: [SessionRecord]
    public var usage: UsageSummary
    public var sources: [SourceStatus]
    public var updatedAt: Date
    public var scan: ScanDiagnostics?
    public var allowedOpenSchemes: [String]?

    public init(
        sessions: [SessionRecord],
        usage: UsageSummary,
        sources: [SourceStatus],
        updatedAt: Date,
        scan: ScanDiagnostics? = nil,
        allowedOpenSchemes: [String]? = nil
    ) {
        self.sessions = sessions
        self.usage = usage
        self.sources = sources
        self.updatedAt = updatedAt
        self.scan = scan
        self.allowedOpenSchemes = allowedOpenSchemes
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
        case .invalidOpenURL: return "打开链接不符合任何已安装插件声明的安全协议。"
        case .openUnavailable: return "该会话尚无已核验的打开链接。"
        case .invalidUsageSnapshot: return "用量快照格式无效或缺少有效窗口数据。"
        }
    }
}

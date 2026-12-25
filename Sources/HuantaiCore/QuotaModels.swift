import Foundation

/// A single rate-limit or allowance window reported by any quota / token-plan plugin.
public struct QuotaWindow: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var usedPercent: Double
    public var windowDurationMins: Int
    public var resetsAt: Date
    public var isPrimary: Bool

    public init(
        id: String,
        label: String,
        usedPercent: Double,
        windowDurationMins: Int,
        resetsAt: Date,
        isPrimary: Bool = false
    ) {
        self.id = id
        self.label = label
        self.usedPercent = usedPercent
        self.windowDurationMins = windowDurationMins
        self.resetsAt = resetsAt
        self.isPrimary = isPrimary
    }

    public var usageWindow: UsageWindow {
        UsageWindow(usedPercent: usedPercent, windowDurationMins: windowDurationMins, resetsAt: resetsAt)
    }

    public var remainingPercent: Double {
        min(100, max(0, 100 - usedPercent))
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, usedPercent, windowDurationMins, resetsAt, isPrimary
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? id
        usedPercent = try container.decode(Double.self, forKey: .usedPercent)
        windowDurationMins = try container.decode(Int.self, forKey: .windowDurationMins)
        resetsAt = try container.decode(Date.self, forKey: .resetsAt)
        isPrimary = try container.decodeIfPresent(Bool.self, forKey: .isPrimary) ?? false
    }
}

/// Optional spendable balance / credits / token pool reported by any quota plugin.
public struct QuotaBalance: Codable, Sendable, Equatable {
    public var label: String
    public var amount: Double?
    public var unit: String?
    public var unlimited: Bool
    public var supportsDailyReserve: Bool

    public init(
        label: String = "余额",
        amount: Double? = nil,
        unit: String? = nil,
        unlimited: Bool = false,
        supportsDailyReserve: Bool = false
    ) {
        self.label = label
        self.amount = unlimited ? nil : amount
        self.unit = unit
        self.unlimited = unlimited
        self.supportsDailyReserve = supportsDailyReserve
    }

    public var displayValue: String {
        if unlimited { return "不限量" }
        guard let amount, amount.isFinite, amount >= 0 else { return "未知" }
        let formatted = Self.formatted(amount)
        if let unit, !unit.isEmpty {
            return "\(formatted) \(unit)"
        }
        return formatted
    }

    public static func formatted(_ amount: Double) -> String {
        if amount > 0 && amount < 1 { return "<1" }
        return amount.formatted(
            .number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0)).rounded(
                rule: .toNearestOrAwayFromZero))
    }

    private enum CodingKeys: String, CodingKey {
        case label, amount, unit, unlimited, supportsDailyReserve
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? "余额"
        unlimited = try container.decodeIfPresent(Bool.self, forKey: .unlimited) ?? false
        unit = try container.decodeIfPresent(String.self, forKey: .unit)
        supportsDailyReserve =
            try container.decodeIfPresent(Bool.self, forKey: .supportsDailyReserve) ?? false
        if unlimited {
            amount = nil
        } else if let text = try? container.decode(String.self, forKey: .amount) {
            amount = Double(text)
        } else {
            amount = try container.decodeIfPresent(Double.self, forKey: .amount)
        }
    }
}

/// Generic daily spending-reserve calculator for any quota provider reporting a spendable balance.
public struct QuotaBalanceBudget: Equatable, Sendable {
    public let reserve: Double
    public let balance: Double
    public var remaining: Double { balance - reserve }

    public init(reserve: Double, balance: Double) {
        self.reserve = reserve
        self.balance = balance
    }

    public var displayText: String { reserveText + " · " + availableText }

    public var reserveText: String {
        reserve > 0 ? "今日至少留 " + QuotaBalance.formatted(ceil(reserve)) : "今天可用完"
    }

    public var availableText: String {
        if remaining < 0 { return "今日已超出 " + QuotaBalance.formatted(-remaining) }
        if reserve == 0 { return "今日还能用 " + QuotaBalance.formatted(balance) }
        let available = min(floor(remaining), balance.rounded() - ceil(reserve))
        if available <= 0 { return "已到今日安全线" }
        return "今日还能用 " + QuotaBalance.formatted(available)
    }

    private static var dayFormat: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
    }

    public static func lastDay(in preferences: UserDefaults) -> Date? {
        preferences.string(forKey: "quotaBalanceLastDay").flatMap { try? dayFormat.parse($0) }
    }

    public static func setLastDay(_ day: Date?, in preferences: UserDefaults) {
        preferences.set(day.map(dayFormat.format), forKey: "quotaBalanceLastDay")
    }
}

/// One trackable quota group inside a quota provider (e.g., default plan, model tier, or internal team pool).
public struct QuotaTrack: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var subtitle: String?
    public var windows: [QuotaWindow]
    public var balance: QuotaBalance?
    public var resetCount: Int?
    public var resetCredits: [ResetCreditExpiry]?

    public init(
        id: String,
        name: String,
        subtitle: String? = nil,
        windows: [QuotaWindow] = [],
        balance: QuotaBalance? = nil,
        resetCount: Int? = nil,
        resetCredits: [ResetCreditExpiry]? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.windows = windows
        self.balance = balance
        self.resetCount = resetCount
        self.resetCredits = resetCredits
    }

    /// Primary window drives the main progress bar, menu bar ring, and daily pace reference.
    public var primaryWindow: QuotaWindow? {
        if let explicit = windows.first(where: \.isPrimary) { return explicit }
        if let weekly = windows.first(where: { $0.id == "weekly" || $0.windowDurationMins == 10080 }) {
            return weekly
        }
        return windows.max(by: { $0.windowDurationMins < $1.windowDurationMins })
    }

    /// Secondary windows (e.g., 5h rolling window) rendered as pill badges alongside the primary bar.
    public var secondaryWindows: [QuotaWindow] {
        guard let primary = primaryWindow else { return windows }
        return windows.filter { $0.id != primary.id }
    }
}

/// Quota snapshot returned by any QuotaProviderPlugin (built-in or external JS/TS).
public struct QuotaProviderSnapshot: Codable, Sendable, Equatable, Identifiable {
    public var pluginID: String
    public var name: String
    public var tracks: [QuotaTrack]
    public var observedAt: Date?
    public var status: String
    public var source: String?
    public var openingBalances: [String: Double]?
    public var refreshFailed: Bool?

    public var id: String { pluginID }

    public init(
        pluginID: String,
        name: String,
        tracks: [QuotaTrack] = [],
        observedAt: Date? = nil,
        status: String = "未连接用量来源",
        source: String? = nil,
        openingBalances: [String: Double]? = nil,
        refreshFailed: Bool? = nil
    ) {
        self.pluginID = pluginID
        self.name = name
        self.tracks = tracks
        self.observedAt = observedAt
        self.status = status
        self.source = source
        self.openingBalances = openingBalances
        self.refreshFailed = refreshFailed
    }

    public func track(id: String) -> QuotaTrack? {
        tracks.first(where: { $0.id == id })
    }

    /// Preserves the first live balance observed on the current calendar day so daily reserves stay stable.
    public mutating func recordOpeningBalances(
        from previous: QuotaProviderSnapshot?,
        calendar: Calendar = .current
    ) {
        guard let observedAt else { return }
        var openings: [String: Double] = [:]
        let sameDay =
            previous?.source == source
            && (previous?.observedAt.map { calendar.isDate($0, inSameDayAs: observedAt) } ?? false)
        for track in tracks {
            guard let balance = track.balance, balance.supportsDailyReserve, let amount = balance.amount
            else {
                continue
            }
            if sameDay,
                let prior = previous?.openingBalances?[track.id]
                    ?? previous?.track(id: track.id)?.balance?.amount
            {
                openings[track.id] = prior
            } else {
                openings[track.id] = amount
            }
        }
        openingBalances = openings.isEmpty ? nil : openings
    }

    public func balanceBudget(
        trackID: String,
        through lastDay: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> QuotaBalanceBudget? {
        guard refreshFailed != true,
            let observedAt, calendar.isDate(observedAt, inSameDayAs: now),
            let track = track(id: trackID),
            let balance = track.balance,
            balance.supportsDailyReserve,
            let amount = balance.amount,
            let lastDay,
            let futureDays = calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: lastDay)
            ).day, futureDays >= 0
        else { return nil }
        let opening = openingBalances?[trackID] ?? amount
        let reserve = opening - opening / Double(futureDays + 1)
        return QuotaBalanceBudget(reserve: reserve, balance: amount)
    }
}

/// Stable selector identifying any menu-bar / UI quota track across built-in and external plugins.
public struct QuotaTrackSelection: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var pluginID: String
    public var trackID: String

    public var id: String { rawValue }
    public var rawValue: String { "\(pluginID):\(trackID)" }

    public init(pluginID: String, trackID: String) {
        self.pluginID = pluginID
        self.trackID = trackID
    }

    public init?(rawValue: String) {
        guard let separator = rawValue.firstIndex(of: ":") else { return nil }
        let pluginID = String(rawValue[..<separator])
        let trackID = String(rawValue[rawValue.index(after: separator)...])
        guard !pluginID.isEmpty, !trackID.isEmpty else { return nil }
        self.pluginID = pluginID
        self.trackID = trackID
    }
}

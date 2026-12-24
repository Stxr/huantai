import Foundation

public enum UsageDate {
    public static func referenceEndText(endsAt: Date?, timeZone: TimeZone = .current) -> String {
        guard let endsAt, endsAt.timeIntervalSince1970.isFinite else { return "待更新" }
        return format(endsAt, pattern: "MM-dd HH:mm", timeZone: timeZone)
    }

    public static func resetText(resetsAt: Date?, timeZone: TimeZone = .current) -> String {
        guard let resetsAt, resetsAt.timeIntervalSince1970.isFinite else { return "重置时间未连接" }
        return format(resetsAt, pattern: "MM-dd(EEE) HH:mm 重置", timeZone: timeZone)
    }

    public static func shortResetTimeText(resetsAt: Date?, timeZone: TimeZone = .current) -> String {
        guard let resetsAt, resetsAt.timeIntervalSince1970.isFinite else { return "待更新" }
        return format(resetsAt, pattern: "HH:mm", timeZone: timeZone) + " 重置"
    }

    public static func creditExpiryText(_ credit: ResetCreditExpiry, timeZone: TimeZone = .current) -> String
    {
        guard credit.expirationKnown else { return "有效期未知" }
        guard let date = credit.expiresAt else { return "不过期" }
        guard date.timeIntervalSince1970.isFinite else { return "有效期未知" }
        return format(date, pattern: "yyyy-MM-dd HH:mm", timeZone: timeZone) + "到期"
    }

    private static func format(_ date: Date, pattern: String, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

public enum UsageResetCountdown {
    /// The countdown describes the weekly window reset, independently of reset credits.
    public static func text(resetsAt: Date?, now: Date = Date()) -> String {
        guard let resetsAt else { return "重置时间未连接" }
        let interval = resetsAt.timeIntervalSince(now)
        guard interval.isFinite, interval < Double(Int.max) else { return "重置时间未连接" }
        guard interval > 0 else { return "等待额度刷新" }
        let seconds = Int(ceil(interval))
        let days = seconds / 86400
        let clock = String(
            format: "%02d:%02d:%02d", seconds % 86400 / 3600, seconds % 3600 / 60, seconds % 60)
        return "重置 " + (days > 0 ? "\(days)天 " : "") + clock
    }
}

public struct UsageProjection: Codable, Sendable, Equatable {
    public var referenceBudgetPercent: Double?
    public var estimatedEndPercent: Double?
    public var greenPercent: Double
    public var overBudgetPercent: Double
    public var status: String
    public var todayReferenceBudgetPercent: Double? = nil
    public var todayReferenceRemainingPercent: Double? = nil
    public var todayReferenceEndsAt: Date? = nil
    public var todayReferenceTimeZone: String? = nil
    public var todayReferenceAllowancePercent: Double? = nil

    /// User reference pace, not an official daily allowance.
    public static func calculate(
        window: UsageWindow?, now: Date = Date(), calendar: Calendar = .current
    ) -> UsageProjection {
        guard let window, window.usedPercent.isFinite, window.usedPercent >= 0,
            window.windowDurationMins > 0
        else {
            return .init(
                referenceBudgetPercent: nil, estimatedEndPercent: nil,
                greenPercent: 0, overBudgetPercent: 0, status: "无用量数据")
        }
        let used = min(window.usedPercent, 100)
        let duration = Double(window.windowDurationMins) * 60
        let elapsed = now.timeIntervalSince(window.resetsAt.addingTimeInterval(-duration))
        guard elapsed >= 0, elapsed < duration else {
            return .init(
                referenceBudgetPercent: nil, estimatedEndPercent: nil,
                greenPercent: used, overBudgetPercent: 0, status: "快照周期已过期或尚未开始")
        }
        let budget = min(100, max(0, elapsed / duration * 100))
        var projection = UsageProjection(
            referenceBudgetPercent: budget, estimatedEndPercent: nil,
            greenPercent: min(used, budget), overBudgetPercent: max(0, used - budget),
            status: "用户自定参考节奏")
        // Reference days are consecutive 24-hour periods anchored to the official reset,
        // not local midnight. A new weekly window starts a fresh allowance and usage total.
        let dayStartOffset = floor(elapsed / 86400) * 86400
        let dayEndOffset = min(duration, dayStartOffset + 86400)
        let todayBudget = dayEndOffset / duration * 100
        projection.todayReferenceBudgetPercent = todayBudget
        projection.todayReferenceRemainingPercent = todayBudget - window.usedPercent
        projection.todayReferenceEndsAt = window.resetsAt.addingTimeInterval(dayEndOffset - duration)
        projection.todayReferenceTimeZone = calendar.timeZone.identifier
        projection.todayReferenceAllowancePercent = (dayEndOffset - dayStartOffset) / duration * 100
        return projection
    }
}

/// A minimal decoder ignores account identity, credit IDs, banners and descriptions.
/// JSON-RPC envelopes and the documented direct response are both accepted.
public enum UsageSnapshotImporter {
    public static func decode(_ data: Data, importedAt: Date = Date()) throws -> UsageSummary {
        guard data.count <= 2 * 1024 * 1024 else { throw HuantaiError.invalidUsageSnapshot }
        let decoder = JSONDecoder()
        let payload =
            try decoder.decode(Envelope.self, from: data).result
            ?? decoder.decode(CodexUsagePayload.self, from: data)
        let summary = payload.summary(
            observedAt: importedAt, status: "离线快照（导入时间，非实时）", source: "offline-import")
        guard summary.weekly != nil || summary.credits != nil || summary.resetCount != nil else {
            throw HuantaiError.invalidUsageSnapshot
        }
        return summary
    }

    private struct Envelope: Decodable {
        var result: CodexUsagePayload?
    }
}

/// Keep the live and offline field selection identical. Reset cards have their own expiration dates.
struct CodexUsagePayload: Decodable {
    private var rateLimits: Limits?
    private var rateLimitsByLimitId: [String: Limits]?
    private var rateLimitResetCredits: ResetCreditsPayload?

    func summary(observedAt: Date, status: String, source: String) -> UsageSummary {
        let codex = rateLimitsByLimitId?["codex"]
        let limits = codex ?? rateLimits
        // Accept a top-level balance only when it belongs to Codex or has no limit identifier.
        let fallback = rateLimits?.limitId == nil || rateLimits?.limitId == "codex" ? rateLimits : nil
        let credits = codex?.credits ?? fallback?.credits
        return UsageSummary(
            weekly: limits?.primary?.weekly ?? limits?.secondary?.weekly,
            credits: credits, resetCount: rateLimitResetCredits?.availableCount,
            resetCredits: rateLimitResetCredits?.credits, observedAt: observedAt,
            status: status, source: source)
    }

    private struct Limits: Decodable {
        var limitId: String?
        var primary: Window?
        var secondary: Window?
        var credits: CodexCredits?

        enum CodingKeys: CodingKey { case limitId, primary, secondary, credits }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            limitId = try? fields.decode(String.self, forKey: .limitId)
            primary = try fields.decodeIfPresent(Window.self, forKey: .primary)
            secondary = try fields.decodeIfPresent(Window.self, forKey: .secondary)
            // A missing or malformed optional balance must not hide the weekly window.
            credits = try? fields.decode(CodexCredits.self, forKey: .credits)
        }
    }

    private struct Window: Decodable {
        var usedPercent: Double
        var windowDurationMins: Int?
        var resetsAt: Double?

        var weekly: UsageWindow? {
            guard windowDurationMins == 10080, (0...100).contains(usedPercent),
                let reset = resetsAt, reset > 0, reset <= Date.distantFuture.timeIntervalSince1970
            else { return nil }
            return UsageWindow(
                usedPercent: usedPercent, windowDurationMins: 10080,
                resetsAt: Date(timeIntervalSince1970: reset))
        }
    }
}

struct ResetCreditsPayload: Decodable {
    var availableCount: Int?
    var credits: [ResetCreditExpiry]?
    enum CodingKeys: String, CodingKey { case availableCount, credits }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? container.decode(Int.self, forKey: .availableCount), value >= 0 {
            availableCount = value
        } else if let value = try? container.decode(String.self, forKey: .availableCount),
            let count = Int(value), count >= 0
        {
            availableCount = count
        } else {
            availableCount = nil
        }
        credits = (try? container.decodeIfPresent([ExpiryPayload].self, forKey: .credits))?
            .prefix(128).map(\.value)
    }

    private struct ExpiryPayload: Decodable {
        let value: ResetCreditExpiry
        enum CodingKeys: String, CodingKey { case expiresAt }
        init(from decoder: Decoder) throws {
            guard let container = try? decoder.container(keyedBy: CodingKeys.self),
                container.contains(.expiresAt)
            else {
                value = ResetCreditExpiry(expirationKnown: false)
                return
            }
            if (try? container.decodeNil(forKey: .expiresAt)) == true {
                value = ResetCreditExpiry()
            } else if let stamp = try? container.decode(Double.self, forKey: .expiresAt),
                stamp.isFinite, stamp > 0, stamp <= Date.distantFuture.timeIntervalSince1970
            {
                value = ResetCreditExpiry(expiresAt: Date(timeIntervalSince1970: stamp))
            } else {
                value = ResetCreditExpiry(expirationKnown: false)
            }
        }
    }
}

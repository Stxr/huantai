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
    /// Countdown until a quota window resets, independent of reset cards.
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

    /// User reference pace across any multi-day quota window, not a vendor daily cap.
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
        // Reference days are consecutive 24-hour periods anchored to the window reset,
        // not local midnight. A new window starts a fresh allowance and usage total.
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

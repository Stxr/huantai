import Foundation

/// Spendable Codex credits are independent of weekly usage and rate-limit reset cards.
public struct CodexCredits: Codable, Equatable, Sendable {
    public let balance: Double?
    public let unlimited: Bool

    enum CodingKeys: CodingKey { case balance, unlimited }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        unlimited = try fields.decodeIfPresent(Bool.self, forKey: .unlimited) ?? false
        if unlimited {
            balance = nil
            return
        }

        // app-server sends a decimal string. Keep its fractional part when computing the daily reserve.
        let amount: Double?
        if let text = try? fields.decode(String.self, forKey: .balance) {
            amount = Double(text)
        } else {
            amount = try? fields.decode(Double.self, forKey: .balance)
        }
        guard let amount, amount.isFinite, amount >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .balance, in: fields, debugDescription: "Invalid Codex credits balance")
        }
        balance = amount
    }

    public var displayValue: String {
        balance.map(Self.formatted) ?? "不限量"
    }

    public static func formatted(_ amount: Double) -> String {
        if amount > 0 && amount < 1 { return "<1" }
        return amount.formatted(
            .number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0)).rounded(
                rule: .toNearestOrAwayFromZero))
    }
}

public struct CodexCreditBudget: Equatable, Sendable {
    public let reserve: Double
    let balance: Double
    public var remaining: Double { balance - reserve }

    public var displayText: String { reserveText + " · " + availableText }

    public var reserveText: String {
        reserve > 0 ? "今日至少留 " + CodexCredits.formatted(ceil(reserve)) : "今天可用完"
    }

    public var availableText: String {
        if remaining < 0 { return "今日已超出 " + CodexCredits.formatted(-remaining) }
        if reserve == 0 { return "今日还能用 " + CodexCredits.formatted(balance) }
        // Never suggest another whole credit when the displayed balance is already at the line.
        let available = min(floor(remaining), balance.rounded() - ceil(reserve))
        if available <= 0 { return "已到今日安全线" }
        return "今日还能用 " + CodexCredits.formatted(available)
    }

    /// Store the selected calendar date without a time of day.
    private static var dayFormat: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
    }

    public static func lastDay(in preferences: UserDefaults) -> Date? {
        preferences.string(forKey: "codexCreditsLastDay").flatMap { try? dayFormat.parse($0) }
    }

    public static func setLastDay(_ day: Date?, in preferences: UserDefaults) {
        preferences.set(day.map(dayFormat.format), forKey: "codexCreditsLastDay")
    }
}

extension UsageSummary {
    /// Keep the first live balance under the same lock as the usage cache. A new sample
    /// must not lower today's target as credits are spent, even across app or CLI restarts.
    mutating func recordCreditsOpening(from previous: UsageSummary, calendar: Calendar = .current) {
        guard source == "codex-app-server", let observedAt else { return }
        creditsOpeningBalance = credits?.balance
        if previous.source == source, let prior = previous.observedAt,
            calendar.isDate(prior, inSameDayAs: observedAt)
        {
            creditsOpeningBalance =
                previous.creditsOpeningBalance ?? previous.credits?.balance ?? credits?.balance
        }
    }

    public func creditBudget(
        through lastDay: Date?, now: Date = Date(), calendar: Calendar = .current
    ) -> CodexCreditBudget? {
        guard source == "codex-app-server", creditsRefreshFailed != true,
            let observedAt, calendar.isDate(observedAt, inSameDayAs: now), let balance = credits?.balance,
            let lastDay,
            let futureDays = calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: lastDay)
            ).day, futureDays >= 0
        else { return nil }

        // Divide the opening balance once. Round only the labels, never the inputs.
        let opening = creditsOpeningBalance ?? balance
        let reserve = opening - opening / Double(futureDays + 1)
        return CodexCreditBudget(reserve: reserve, balance: balance)
    }
}

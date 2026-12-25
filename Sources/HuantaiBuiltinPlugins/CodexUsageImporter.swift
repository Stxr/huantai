import Foundation
import HuantaiCore

/// Decodes official Codex `account/rateLimits/read` responses (both live stdio and offline JSON snapshots)
/// directly into Huantai's generic `QuotaProviderSnapshot`.
public enum UsageSnapshotImporter {
    public static func decode(_ data: Data, importedAt: Date = Date()) throws -> QuotaProviderSnapshot {
        guard data.count <= 2 * 1024 * 1024 else { throw HuantaiError.invalidUsageSnapshot }
        let decoder = JSONDecoder()
        let payload =
            try decoder.decode(Envelope.self, from: data).result
            ?? decoder.decode(CodexUsagePayload.self, from: data)
        let snapshot = payload.quotaSnapshot(
            observedAt: importedAt, status: "离线快照（导入时间，非实时）", source: "offline-import")
        let track = snapshot.tracks.first
        guard track?.primaryWindow != nil || track?.balance != nil || track?.resetCount != nil else {
            throw HuantaiError.invalidUsageSnapshot
        }
        return snapshot
    }

    private struct Envelope: Decodable {
        var result: CodexUsagePayload?
    }
}

public struct CodexUsagePayload: Decodable {
    private var rateLimits: Limits?
    private var rateLimitsByLimitId: [String: Limits]?
    private var rateLimitResetCredits: ResetCreditsPayload?

    public func quotaSnapshot(observedAt: Date, status: String, source: String) -> QuotaProviderSnapshot {
        let codex = rateLimitsByLimitId?["codex"]
        let limits = codex ?? rateLimits
        let fallback = rateLimits?.limitId == nil || rateLimits?.limitId == "codex" ? rateLimits : nil
        let rawCredits = codex?.credits ?? fallback?.credits

        var windows: [QuotaWindow] = []
        if let weekly = limits?.primary?.weekly ?? limits?.secondary?.weekly {
            windows.append(
                QuotaWindow(
                    id: "weekly",
                    label: "周额度",
                    usedPercent: weekly.usedPercent,
                    windowDurationMins: weekly.windowDurationMins,
                    resetsAt: weekly.resetsAt,
                    isPrimary: true))
        }
        let balance = rawCredits.map {
            QuotaBalance(
                label: "Credits",
                amount: $0.balance,
                unit: nil,
                unlimited: $0.unlimited,
                supportsDailyReserve: source == "codex-app-server")
        }
        let track = QuotaTrack(
            id: "default",
            name: "Codex",
            windows: windows,
            balance: balance,
            resetCount: rateLimitResetCredits?.availableCount,
            resetCredits: rateLimitResetCredits?.credits)
        return QuotaProviderSnapshot(
            pluginID: BuiltinPluginID.codexQuota,
            name: "Codex",
            tracks: [track],
            observedAt: observedAt,
            status: status,
            source: source)
    }

    private struct RawCredits: Decodable {
        let balance: Double?
        let unlimited: Bool

        enum CodingKeys: CodingKey { case balance, unlimited }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            unlimited = try fields.decodeIfPresent(Bool.self, forKey: .unlimited) ?? false
            if unlimited {
                balance = nil
                return
            }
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
    }

    private struct Limits: Decodable {
        var limitId: String?
        var primary: Window?
        var secondary: Window?
        var credits: RawCredits?

        enum CodingKeys: CodingKey { case limitId, primary, secondary, credits }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            limitId = try? fields.decode(String.self, forKey: .limitId)
            primary = try fields.decodeIfPresent(Window.self, forKey: .primary)
            secondary = try fields.decodeIfPresent(Window.self, forKey: .secondary)
            credits = try? fields.decode(RawCredits.self, forKey: .credits)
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

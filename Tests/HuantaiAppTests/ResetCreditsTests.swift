import HuantaiBuiltinPlugins
import HuantaiCore
import XCTest

@testable import HuantaiApp

final class ResetCreditsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000)

    private func usage(resetCount: Int? = nil, resetCredits: [ResetCreditExpiry]? = nil) -> UsageSummary {
        UsageSummary(providers: [
            QuotaProviderSnapshot(
                pluginID: BuiltinPluginID.codexQuota,
                name: "Codex",
                tracks: [
                    QuotaTrack(
                        id: "default", name: "Codex",
                        resetCount: resetCount, resetCredits: resetCredits)
                ])
        ])
    }

    func testWarningStartsAtThreeDaysAndUsesEarliestAvailableExpiry() {
        let deadline = now.addingTimeInterval(3 * 86400)
        var credits = [
            ResetCreditExpiry(expiresAt: deadline.addingTimeInterval(86400)),
            ResetCreditExpiry(expiresAt: deadline.addingTimeInterval(1)),
        ]
        XCTAssertFalse(
            ResetCreditsBadge.isExpiringSoon(usage(resetCount: 2, resetCredits: credits), now: now))
        credits[1].expiresAt = deadline
        XCTAssertTrue(ResetCreditsBadge.isExpiringSoon(usage(resetCount: 2, resetCredits: credits), now: now))
        credits[1].expiresAt = now.addingTimeInterval(1)
        XCTAssertTrue(ResetCreditsBadge.isExpiringSoon(usage(resetCount: 2, resetCredits: credits), now: now))
    }

    func testExpiredUnknownAndNonExpiringCreditsDoNotWarn() {
        let summary = usage(
            resetCount: 4,
            resetCredits: [
                ResetCreditExpiry(expiresAt: now),
                ResetCreditExpiry(expiresAt: now.addingTimeInterval(-1)),
                ResetCreditExpiry(),
                ResetCreditExpiry(expiresAt: now.addingTimeInterval(60), expirationKnown: false),
            ])
        XCTAssertFalse(ResetCreditsBadge.isExpiringSoon(summary, now: now))
        XCTAssertFalse(ResetCreditsBadge.isExpiringSoon(usage(resetCount: 2), now: now))
    }

    func testUnavailableCreditsDoNotWarn() {
        let credits = [ResetCreditExpiry(expiresAt: now.addingTimeInterval(60))]
        XCTAssertFalse(ResetCreditsBadge.isExpiringSoon(usage(resetCredits: credits), now: now))
        XCTAssertFalse(
            ResetCreditsBadge.isExpiringSoon(usage(resetCount: 0, resetCredits: credits), now: now))
        let summary = usage(resetCount: 1, resetCredits: [ResetCreditExpiry()] + credits)
        XCTAssertFalse(ResetCreditsBadge.isExpiringSoon(summary, now: now))
    }
}

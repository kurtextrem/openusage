import XCTest
@testable import OpenUsage

/// Pins an available rate-limit reset credit's expiry-window boundaries independently from notification
/// delivery and per-credit deduplication.
final class ResetExpiryReminderLogicTests: XCTestCase {
    private let expiry = Date(timeIntervalSince1970: 1_700_000_000)

    func testReminderStartsAtTheSelectedLeadTime() {
        XCTAssertFalse(
            ResetExpiryReminderLogic.isDue(
                expiry: expiry,
                now: expiry.addingTimeInterval(-3_601),
                leadTime: .oneHour
            )
        )
        XCTAssertTrue(
            ResetExpiryReminderLogic.isDue(
                expiry: expiry,
                now: expiry.addingTimeInterval(-3_600),
                leadTime: .oneHour
            )
        )
    }

    func testReminderSkipsDisabledAndPassedExpiries() {
        XCTAssertFalse(
            ResetExpiryReminderLogic.isDue(
                expiry: expiry,
                now: expiry.addingTimeInterval(-60),
                leadTime: .off
            )
        )
        XCTAssertFalse(
            ResetExpiryReminderLogic.isDue(
                expiry: expiry,
                now: expiry,
                leadTime: .oneHour
            )
        )
    }

    func testExpiryTimestampJitterMatchesTheSameCredit() {
        XCTAssertTrue(
            ResetExpiryReminderLogic.matches(expiry, expiry.addingTimeInterval(0.5))
        )
        XCTAssertFalse(
            ResetExpiryReminderLogic.matches(expiry, expiry.addingTimeInterval(1.1))
        )
    }
}

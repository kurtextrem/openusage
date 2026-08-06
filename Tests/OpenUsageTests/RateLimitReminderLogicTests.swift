import XCTest
@testable import OpenUsage

/// Pins shared reminder boundaries and the user-facing reset-period classification independently from
/// notification delivery and evaluator state.
final class RateLimitReminderLogicTests: XCTestCase {
    private let event = Date(timeIntervalSince1970: 1_700_000_000)

    func testReminderStartsAtTheSelectedLeadTime() {
        XCTAssertFalse(
            RateLimitReminderLogic.isDue(
                at: event,
                now: event.addingTimeInterval(-3_601),
                leadTime: .oneHour
            )
        )
        XCTAssertTrue(
            RateLimitReminderLogic.isDue(
                at: event,
                now: event.addingTimeInterval(-3_600),
                leadTime: .oneHour
            )
        )
    }

    func testReminderSkipsPassedEventsAndEmptySelections() {
        XCTAssertFalse(
            RateLimitReminderLogic.isDue(
                at: event,
                now: event,
                leadTime: .oneHour
            )
        )
        XCTAssertTrue(
            RateLimitReminderLogic.dueLeadTimes(
                at: event,
                now: event.addingTimeInterval(-60),
                leadTimes: []
            ).isEmpty
        )
    }

    func testDueLeadTimesPutTheMostUrgentChoiceFirst() {
        XCTAssertEqual(
            RateLimitReminderLogic.dueLeadTimes(
                at: event,
                now: event.addingTimeInterval(-30 * 60),
                leadTimes: [.twentyFourHours, .oneHour]
            ),
            [.oneHour, .twentyFourHours]
        )
    }

    func testTimestampJitterMatchesTheSameEvent() {
        XCTAssertTrue(
            RateLimitReminderLogic.matches(event, event.addingTimeInterval(0.5))
        )
        XCTAssertFalse(
            RateLimitReminderLogic.matches(event, event.addingTimeInterval(1.1))
        )
    }

    func testClassifiesOnlyNamedResetPeriods() {
        XCTAssertEqual(RateLimitReminderLogic.scope(for: MetricPeriod.sessionMs), .session)
        XCTAssertEqual(RateLimitReminderLogic.scope(for: MetricPeriod.weekMs), .weekly)
        XCTAssertEqual(RateLimitReminderLogic.scope(for: MetricPeriod.monthMs), .monthly)

        // A daily or unusual cadence has no matching Settings label, so it must not be repurposed as a
        // Session / Weekly / Monthly notification without the user asking for that category.
        XCTAssertNil(RateLimitReminderLogic.scope(for: MetricPeriod.dayMs))
        XCTAssertNil(RateLimitReminderLogic.scope(for: 14 * MetricPeriod.dayMs))
    }

    func testSessionOnlyOffersReachableReminderLeadTimes() {
        XCTAssertEqual(
            RateLimitResetScope.session.availableReminderLeadTimes,
            [.oneHour, .tenMinutes]
        )
        XCTAssertEqual(
            RateLimitResetScope.weekly.availableReminderLeadTimes,
            RateLimitReminderLeadTime.allCases
        )
        XCTAssertEqual(
            RateLimitResetScope.monthly.availableReminderLeadTimes,
            RateLimitReminderLeadTime.allCases
        )
    }
}

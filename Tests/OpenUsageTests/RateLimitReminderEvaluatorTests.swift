import XCTest
@testable import OpenUsage

/// Exercises multi-select delivery independently from the periodic store: both evaluators must retain
/// each event's earlier threshold while still allowing the nearer, separately selected threshold later.
@MainActor
final class RateLimitReminderEvaluatorTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private final class Recorder {
        var posts: [(String, String, String, String)] = []
    }

    private func makeUserDefaults(_ name: String) -> UserDefaults {
        let suite = "RateLimitReminderEvaluatorTests.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func upcomingMetric(
        key: String = "test.weekly",
        title: String = "Weekly",
        periodDurationMs: Int = MetricPeriod.weekMs,
        resetsAt: Date
    ) -> UpcomingResetNotificationEvaluator.Metric {
        UpcomingResetNotificationEvaluator.Metric(
            key: key,
            providerID: "test",
            data: WidgetData(
                title: title,
                icon: .providerMark("cursor"),
                kind: .percent,
                used: 50,
                limit: 100,
                resetsAt: resetsAt,
                periodDurationMs: periodDurationMs
            )
        )
    }

    private func resetCreditMetric(expiresAt: Date) -> ResetExpiryNotificationEvaluator.Metric {
        var data = WidgetData(
            title: "Rate Limit Resets",
            icon: .providerMark("cursor"),
            kind: .count,
            used: 1,
            limit: nil
        )
        data.showsResetExpiries = true
        data.expiriesAt = [expiresAt]
        return ResetExpiryNotificationEvaluator.Metric(
            key: "test.credits",
            providerID: "test",
            data: data
        )
    }

    private func post(into recorder: Recorder) -> @MainActor (String, String, String, String) async -> Bool {
        { id, title, subtitle, body in
            recorder.posts.append((id, title, subtitle, body))
            return true
        }
    }

    func testUpcomingResetDeliversEachSelectedLeadTime() async {
        let evaluator = UpcomingResetNotificationEvaluator(defaults: makeUserDefaults("upcoming-multiple"))
        let recorder = Recorder()
        let reset = base.addingTimeInterval(24 * 60 * 60)
        let metric = upcomingMetric(resetsAt: reset)

        await evaluator.evaluate(
            metrics: [metric],
            leadTimesByScope: [.weekly: [.twentyFourHours, .oneHour]],
            now: base,
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )
        await evaluator.evaluate(
            metrics: [metric],
            leadTimesByScope: [.weekly: [.twentyFourHours, .oneHour]],
            now: reset.addingTimeInterval(-60 * 60),
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )

        XCTAssertEqual(
            recorder.posts.map(\.0),
            [
                "test.upcomingReset.weekly.twentyFourHours",
                "test.upcomingReset.weekly.oneHour"
            ]
        )
    }

    func testResetCreditDeliversEachSelectedLeadTime() async {
        let evaluator = ResetExpiryNotificationEvaluator(defaults: makeUserDefaults("credit-multiple"))
        let recorder = Recorder()
        let expiry = base.addingTimeInterval(24 * 60 * 60)
        let metric = resetCreditMetric(expiresAt: expiry)

        await evaluator.evaluate(
            metrics: [metric],
            leadTimes: [.twentyFourHours, .oneHour],
            now: base,
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )
        await evaluator.evaluate(
            metrics: [metric],
            leadTimes: [.twentyFourHours, .oneHour],
            now: expiry.addingTimeInterval(-60 * 60),
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )

        XCTAssertEqual(
            recorder.posts.map(\.0),
            [
                "test.resetExpiry.twentyFourHours",
                "test.resetExpiry.oneHour"
            ]
        )
    }

    func testLateFirstObservationSendsOnlyTheMostUrgentLeadTime() async {
        let evaluator = UpcomingResetNotificationEvaluator(defaults: makeUserDefaults("late-first-observation"))
        let recorder = Recorder()
        let reset = base.addingTimeInterval(30 * 60)
        let metric = upcomingMetric(resetsAt: reset)

        // First enable or launch can happen after the 24-hour and 1-hour boundaries. The user gets the
        // useful imminent 1-hour alert only, not a pair of stale notifications.
        await evaluator.evaluate(
            metrics: [metric],
            leadTimesByScope: [.weekly: [.twentyFourHours, .oneHour]],
            now: base,
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )
        await evaluator.evaluate(
            metrics: [metric],
            leadTimesByScope: [.weekly: [.twentyFourHours, .oneHour]],
            now: reset.addingTimeInterval(-10 * 60),
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )

        XCTAssertEqual(recorder.posts.map(\.0), ["test.upcomingReset.weekly.oneHour"])
    }

    func testAddingALongerLeadTimeDoesNotBackfillAStaleNotification() async {
        let evaluator = UpcomingResetNotificationEvaluator(defaults: makeUserDefaults("stale-longer-lead"))
        let recorder = Recorder()
        let reset = base.addingTimeInterval(60 * 60)
        let metric = upcomingMetric(resetsAt: reset)

        await evaluator.evaluate(
            metrics: [metric],
            leadTimesByScope: [.weekly: [.oneHour]],
            now: base,
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )
        // The 1-hour reminder already fired. Adding 24 hours later must not produce a late 24-hour
        // banner while the reset is only 30 minutes away.
        await evaluator.evaluate(
            metrics: [metric],
            leadTimesByScope: [.weekly: [.twentyFourHours, .oneHour]],
            now: reset.addingTimeInterval(-30 * 60),
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )

        XCTAssertEqual(recorder.posts.map(\.0), ["test.upcomingReset.weekly.oneHour"])
    }

    func testDeliveredUpcomingResetStaysDeduplicatedAfterRelaunch() async {
        let defaults = makeUserDefaults("relaunch-deduplication")
        let recorder = Recorder()
        let reset = base.addingTimeInterval(60 * 60)
        let metric = upcomingMetric(resetsAt: reset)

        await UpcomingResetNotificationEvaluator(defaults: defaults).evaluate(
            metrics: [metric],
            leadTimesByScope: [.weekly: [.oneHour]],
            now: base,
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )
        // Recreate the evaluator to model closing the banner, quitting, and reopening OpenUsage before
        // this same reset. Its accepted delivery history must prevent a second banner.
        await UpcomingResetNotificationEvaluator(defaults: defaults).evaluate(
            metrics: [metric],
            leadTimesByScope: [.weekly: [.oneHour]],
            now: reset.addingTimeInterval(-30 * 60),
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )

        XCTAssertEqual(recorder.posts.map(\.0), ["test.upcomingReset.weekly.oneHour"])
    }

    func testUpcomingResetUsesLeadTimesConfiguredForItsOwnType() async {
        let evaluator = UpcomingResetNotificationEvaluator(defaults: makeUserDefaults("per-type-lead-times"))
        let recorder = Recorder()
        let sessionReset = base.addingTimeInterval(5 * 60 * 60)
        let weeklyReset = base.addingTimeInterval(24 * 60 * 60)
        let metrics = [
            upcomingMetric(
                key: "test.session",
                title: "Session",
                periodDurationMs: MetricPeriod.sessionMs,
                resetsAt: sessionReset
            ),
            upcomingMetric(resetsAt: weeklyReset)
        ]
        let leadTimesByScope: [RateLimitResetScope: Set<RateLimitReminderLeadTime>] = [
            .session: [.oneHour],
            .weekly: [.twentyFourHours]
        ]

        // The Session is five hours away: it must not inherit the Weekly 24-hour choice.
        await evaluator.evaluate(
            metrics: metrics,
            leadTimesByScope: leadTimesByScope,
            now: base,
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )
        XCTAssertEqual(recorder.posts.map(\.0), ["test.upcomingReset.weekly.twentyFourHours"])

        await evaluator.evaluate(
            metrics: metrics,
            leadTimesByScope: leadTimesByScope,
            now: sessionReset.addingTimeInterval(-60 * 60),
            providerName: { _ in "Test" },
            post: post(into: recorder)
        )
        XCTAssertEqual(
            recorder.posts.map(\.0),
            ["test.upcomingReset.weekly.twentyFourHours", "test.upcomingReset.session.oneHour"]
        )
    }
}

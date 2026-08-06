import Foundation

/// Owns notification state for bounded rate-limit windows that are about to reset. This is separate from
/// reset-credit expiry state because a metric has one rolling reset timestamp, whereas a credit row can
/// hold many individually expiring credits.
@MainActor
final class UpcomingResetNotificationEvaluator {
    private static let deliveryStateKey = "openusage.notifications.upcomingResetDeliveryState.v1"

    /// One visible bounded metric with a reset timestamp for this evaluation pass, already resolved by
    /// `WidgetDataStore` so this evaluator stays independent from snapshots and layout state.
    struct Metric {
        let key: String
        let providerID: String
        let data: WidgetData
    }

    /// Delivery state for each provider + descriptor reset window. Each selected lead time is recorded
    /// independently, allowing a 24-hour heads-up and a later 1-hour reminder for the same window.
    private let defaults: UserDefaults
    private var reminderStates: [String: RateLimitReminderDeliveryState]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.reminderStates = RateLimitReminderDeliveryStateStore.load(
            [String: RateLimitReminderDeliveryState].self,
            defaults: defaults,
            key: Self.deliveryStateKey,
            defaultValue: [:]
        )
    }

    func evaluate(
        metrics: [Metric],
        leadTimesByScope: [RateLimitResetScope: Set<RateLimitReminderLeadTime>],
        now: Date,
        providerName: @MainActor (String) -> String,
        post: @MainActor (String, String, String, String) async -> Bool
    ) async {
        // No selected reset-type lead time must clear prior state: re-enabling it later is a fresh user
        // choice and should still be able to notify for a reset that is then approaching.
        guard leadTimesByScope.values.contains(where: { !$0.isEmpty }) else {
            updateReminderStates([:])
            return
        }

        var nextState: [String: RateLimitReminderDeliveryState] = [:]
        for metric in metrics {
            let data = metric.data
            guard let resetsAt = data.resetsAt,
                  let scope = RateLimitReminderLogic.scope(for: data.periodDurationMs),
                  let configuredLeadTimes = leadTimesByScope[scope],
                  resetsAt > now
            else {
                continue
            }
            // Settings hides unreachable Session choices, and the evaluator repeats that boundary so a
            // malformed preference cannot accidentally schedule a 12- or 24-hour Session notification.
            let leadTimes = configuredLeadTimes.intersection(Set(scope.availableReminderLeadTimes))
            guard !leadTimes.isEmpty else { continue }

            let matchingPriorState = reminderStates[metric.key].flatMap { priorState in
                RateLimitReminderLogic.matches(priorState.date, resetsAt) ? priorState : nil
            }
            var state = matchingPriorState ?? RateLimitReminderDeliveryState(date: resetsAt)
            // Retain the latest provider timestamp so repeated tiny corrections cannot drift outside the
            // jitter tolerance and turn into duplicate reminders.
            state.date = resetsAt
            let dueLeadTimes = RateLimitReminderLogic.dueLeadTimes(
                at: resetsAt,
                now: now,
                leadTimes: leadTimes
            )
            // A delivered shorter threshold proves this window has already alerted at its most useful
            // urgency. Do not backfill a longer, stale threshold after a Settings change.
            guard let leadTime = dueLeadTimes.first,
                  !state.deliveredLeadTimes.contains(leadTime)
            else {
                if matchingPriorState != nil { nextState[metric.key] = state }
                continue
            }

            let subtitle = "\(providerName(metric.providerID)) \(data.title)"
            let delivered = await post(
                "\(metric.providerID).upcomingReset.\(scope.rawValue).\(leadTime.rawValue)",
                "Rate Limit Reset Soon",
                subtitle,
                "The \(scope.notificationDescription) rate limit resets in \(leadTime.durationDescription)."
            )
            if delivered {
                // A wake can skip several thresholds. Mark them all after sending the most urgent due
                // reminder so a person sees one timely alert, not a stack of late messages.
                state.deliveredLeadTimes.formUnion(dueLeadTimes)
                nextState[metric.key] = state
                AppLog.debug(.notifications, "upcoming reset reminder delivered: \(metric.key) resets=\(OpenUsageISO8601.string(from: resetsAt)) scope=\(scope.rawValue) lead=\(leadTime.rawValue)")
            } else if matchingPriorState != nil {
                // Keep already-delivered thresholds while this new one remains eligible for retry.
                nextState[metric.key] = state
            }
        }
        // Hidden/disabled rows, expired windows, and reset types with no configured lead time disappear
        // from state with this pass so stale history never affects a later, different reset window.
        updateReminderStates(nextState)
    }

    /// Persist accepted delivery history across a relaunch, because banner dismissal itself does not
    /// produce an app callback that could otherwise carry the deduplication state forward. Skip an
    /// unchanged periodic pass to avoid unnecessary preference writes.
    private func updateReminderStates(_ nextState: [String: RateLimitReminderDeliveryState]) {
        guard reminderStates != nextState else { return }
        reminderStates = nextState
        if nextState.isEmpty {
            defaults.removeObject(forKey: Self.deliveryStateKey)
            return
        }
        RateLimitReminderDeliveryStateStore.save(
            reminderStates,
            defaults: defaults,
            key: Self.deliveryStateKey
        )
    }
}

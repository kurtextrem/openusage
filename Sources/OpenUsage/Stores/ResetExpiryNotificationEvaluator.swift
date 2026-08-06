import Foundation

/// Owns the notification state for individual Codex rate-limit reset credits. It is separate from pace
/// alerts because credits are unbounded value rows and each credit has its own expiry rather than a
/// shared usage-window reset.
@MainActor
final class ResetExpiryNotificationEvaluator {
    private static let deliveryStateKey = "openusage.notifications.resetExpiryDeliveryState.v1"

    /// One visible reset-credit row for this evaluation pass, already resolved by `WidgetDataStore`.
    struct Metric {
        let key: String
        let providerID: String
        let data: WidgetData
    }

    /// Delivery state for every reset credit, keyed by its row. Each credit remembers individual lead
    /// times so a 24-hour heads-up never suppresses a later 1-hour reminder for the same expiry.
    private let defaults: UserDefaults
    private var reminderStates: [String: [RateLimitReminderDeliveryState]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.reminderStates = RateLimitReminderDeliveryStateStore.load(
            [String: [RateLimitReminderDeliveryState]].self,
            defaults: defaults,
            key: Self.deliveryStateKey,
            defaultValue: [:]
        )
    }

    func evaluate(
        metrics: [Metric],
        leadTimes: Set<RateLimitReminderLeadTime>,
        now: Date,
        providerName: @MainActor (String) -> String,
        post: @MainActor (String, String, String, String) async -> Bool
    ) async {
        // Turning every choice off is a fresh opt-out, so forget delivery state. Re-enabling it later can
        // still remind about an approaching credit rather than silently inheriting an old decision.
        guard !leadTimes.isEmpty else {
            updateReminderStates([:])
            return
        }

        var nextState: [String: [RateLimitReminderDeliveryState]] = [:]
        for metric in metrics {
            let priorStates = reminderStates[metric.key] ?? []
            var nextStates: [RateLimitReminderDeliveryState] = []

            for expiry in metric.data.expiriesAt.sorted() where expiry > now {
                let priorIndex = priorStates.firstIndex { RateLimitReminderLogic.matches($0.date, expiry) }
                var state = priorIndex.map { priorStates[$0] }
                    ?? RateLimitReminderDeliveryState(date: expiry)
                // Keep the provider's current timestamp, rather than the prior one, so a series of small
                // corrections never accumulates past the jitter tolerance and creates a duplicate credit.
                state.date = expiry
                let dueLeadTimes = RateLimitReminderLogic.dueLeadTimes(
                    at: expiry,
                    now: now,
                    leadTimes: leadTimes
                )

                // The shortest due choice is the only useful alert at this moment. If it already fired,
                // do not backfill a longer, stale threshold that was added later in Settings.
                guard let leadTime = dueLeadTimes.first,
                      !state.deliveredLeadTimes.contains(leadTime)
                else {
                    // A known credit may be outside a newly selected lead time after a timestamp correction;
                    // retain its delivered history so it cannot repeat if the correction moves back.
                    if priorIndex != nil { nextStates.append(state) }
                    continue
                }

                let subtitle = "\(providerName(metric.providerID)) \(metric.data.title)"
                let delivered = await post(
                    "\(metric.providerID).resetExpiry.\(leadTime.rawValue)",
                    "Reset Expiring",
                    subtitle,
                    "A rate limit reset expires in \(leadTime.durationDescription)."
                )
                if delivered {
                    // If launch or wake skipped multiple thresholds, consume all already-crossed choices
                    // after delivering the closest one. This avoids a stack of stale 24h/12h alerts.
                    state.deliveredLeadTimes.formUnion(dueLeadTimes)
                    nextStates.append(state)
                    AppLog.debug(.notifications, "reset expiry reminder delivered: \(metric.key) expires=\(OpenUsageISO8601.string(from: expiry)) lead=\(leadTime.rawValue)")
                } else if priorIndex != nil {
                    // Preserve earlier successful reminders while leaving this lead time unconsumed to
                    // retry delivery on the next refresh.
                    nextStates.append(state)
                }
            }
            if !nextStates.isEmpty { nextState[metric.key] = nextStates }
        }
        // State for a hidden/disabled reset-credit row, a claimed credit, or an expired credit is pruned
        // with this pass so only the live credit list participates in future deduplication.
        updateReminderStates(nextState)
    }

    /// Persist only accepted deliveries, so a dismissal remains dismissed even if OpenUsage relaunches
    /// before the underlying reset expires. Skip an unchanged five-minute pass to avoid needless writes.
    private func updateReminderStates(_ nextState: [String: [RateLimitReminderDeliveryState]]) {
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

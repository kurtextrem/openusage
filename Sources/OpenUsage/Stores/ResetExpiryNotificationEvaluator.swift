import Foundation

/// Owns the notification state for individual Codex rate-limit reset credits. It is separate from pace
/// alerts because credits are unbounded value rows and each credit has its own expiry rather than a
/// shared usage-window reset.
@MainActor
final class ResetExpiryNotificationEvaluator {
    /// One visible reset-credit row for this evaluation pass, already resolved by `WidgetDataStore`.
    struct Metric {
        let key: String
        let providerID: String
        let data: WidgetData
    }

    /// Expiry instants that were successfully delivered, keyed by the reset-credit row. Entries are
    /// refreshed to the provider's latest timestamp each pass so small timestamp jitter stays deduped.
    private var remindedExpiries: [String: [Date]] = [:]

    func evaluate(
        metrics: [Metric],
        leadTime: ResetExpiryReminderLeadTime,
        now: Date,
        providerName: @MainActor (String) -> String,
        post: @MainActor (String, String, String, String) async -> Bool
    ) async {
        var nextState: [String: [Date]] = [:]
        for metric in metrics {
            let priorExpiries = remindedExpiries[metric.key] ?? []
            var nextExpiries: [Date] = []

            for expiry in metric.data.expiriesAt.sorted() where expiry > now {
                if priorExpiries.contains(where: { ResetExpiryReminderLogic.matches($0, expiry) }) {
                    // Keep the current provider timestamp, rather than the prior one, so a series of
                    // small corrections never accumulates past the jitter tolerance and re-fires.
                    nextExpiries.append(expiry)
                    continue
                }
                guard ResetExpiryReminderLogic.isDue(expiry: expiry, now: now, leadTime: leadTime) else {
                    continue
                }

                let subtitle = "\(providerName(metric.providerID)) \(metric.data.title)"
                let delivered = await post(
                    "\(metric.providerID).resetExpiry",
                    "Reset Expiring",
                    subtitle,
                    "A rate limit reset expires in \(leadTime.durationDescription) or less."
                )
                // A denied or failed delivery deliberately does not enter `nextExpiries`; the following
                // refresh will retry instead of silently losing the reminder for this reset credit.
                if delivered {
                    nextExpiries.append(expiry)
                    AppLog.debug(.notifications, "reset expiry reminder delivered: \(metric.key) expires=\(OpenUsageISO8601.string(from: expiry)) lead=\(leadTime.rawValue)")
                }
            }
            if !nextExpiries.isEmpty { nextState[metric.key] = nextExpiries }
        }
        // State for a hidden/disabled reset-credit row, a claimed credit, or an expired credit is pruned
        // with this pass so only the live credit list participates in future deduplication.
        remindedExpiries = nextState
    }
}

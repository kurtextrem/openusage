import Foundation

/// Pure decision logic for an available rate-limit reset credit's one-time expiry reminder. Keeping the
/// time-window check out of notification delivery makes its boundary behavior deterministic in tests.
enum ResetExpiryReminderLogic {
    /// An expiry is due once it enters the selected lead-time window, but never after it has passed.
    static func isDue(expiry: Date, now: Date, leadTime: ResetExpiryReminderLeadTime) -> Bool {
        guard let duration = leadTime.duration else { return false }
        return expiry > now && expiry.timeIntervalSince(now) <= duration
    }

    /// Provider timestamps can move by milliseconds between refreshes. Treat values within the shared
    /// reset-window tolerance as the same credit so a harmless timestamp correction cannot re-notify.
    static func matches(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) <= PaceNotificationLogic.resetWindowJitterTolerance
    }
}

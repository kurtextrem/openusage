import Foundation

/// Successfully delivered lead times for one expiry or reset timestamp. The date is kept beside the
/// selections because providers can refine a timestamp by fractions of a second between refreshes.
struct RateLimitReminderDeliveryState: Codable, Equatable, Sendable {
    var date: Date
    var deliveredLeadTimes: Set<RateLimitReminderLeadTime> = []
}

/// Local persistence for reminder delivery history. macOS does not tell the app when a person dismisses
/// a banner, so retaining successful scheduling across a relaunch is what prevents a closed alert from
/// returning for the exact same reset window.
enum RateLimitReminderDeliveryStateStore {
    static func load<Value: Decodable>(
        _ type: Value.Type,
        defaults: UserDefaults,
        key: String,
        defaultValue: Value
    ) -> Value {
        guard let data = defaults.data(forKey: key) else { return defaultValue }
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            // A damaged local cache must never make reminders silently disappear forever. Log it and
            // discard only this derived history; the next successful delivery writes a clean value.
            AppLog.warn(.notifications, "discarding malformed reminder delivery history: \(error.localizedDescription)")
            defaults.removeObject(forKey: key)
            return defaultValue
        }
    }

    static func save<Value: Encodable>(_ value: Value, defaults: UserDefaults, key: String) {
        do {
            defaults.set(try JSONEncoder().encode(value), forKey: key)
        } catch {
            // Delivery still happened, so surface a diagnostic rather than pretending this persistence
            // failure is harmless; the current process retains its in-memory deduplication state.
            AppLog.error(.notifications, "saving reminder delivery history failed: \(error.localizedDescription)")
        }
    }
}

/// Pure decision logic shared by reset-credit expiry and upcoming rate-limit-window reminders. Keeping
/// time-window checks and period classification outside delivery makes boundaries deterministic in tests.
enum RateLimitReminderLogic {
    /// An event is due once it enters the selected lead-time window, but never after it has passed.
    static func isDue(at date: Date, now: Date, leadTime: RateLimitReminderLeadTime) -> Bool {
        date > now && date.timeIntervalSince(now) <= leadTime.duration
    }

    /// Returns selected thresholds that have been crossed, shortest first. If the app first observes an
    /// event after several thresholds have passed (after launch or wake), evaluators send only the first
    /// value here so people receive the useful imminent alert instead of a burst of late reminders.
    static func dueLeadTimes(
        at date: Date,
        now: Date,
        leadTimes: Set<RateLimitReminderLeadTime>
    ) -> [RateLimitReminderLeadTime] {
        leadTimes
            .filter { isDue(at: date, now: now, leadTime: $0) }
            .sorted { $0.duration < $1.duration }
    }

    /// Provider timestamps can move by milliseconds between refreshes. Treat values within the shared
    /// reset-window tolerance as the same event so a harmless timestamp correction cannot re-notify.
    static func matches(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) <= PaceNotificationLogic.resetWindowJitterTolerance
    }

    /// Maps only periods the Settings UI can name accurately. A sub-day period is a session; a window
    /// around one week is weekly; and an anchored billing-length window is monthly. Daily and unfamiliar
    /// cadences deliberately return `nil` rather than being silently labeled as one of these choices.
    static func scope(for periodDurationMs: Int?) -> RateLimitResetScope? {
        guard let periodDurationMs, periodDurationMs > 0 else { return nil }
        let duration = TimeInterval(periodDurationMs) / 1000
        let day = TimeInterval(MetricPeriod.dayMs) / 1000

        if duration < day { return .session }
        if (5 * day..<14 * day).contains(duration) { return .weekly }
        if (20 * day...40 * day).contains(duration) { return .monthly }
        return nil
    }
}

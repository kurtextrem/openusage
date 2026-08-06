import Foundation
import Observation

/// How far before a rate-limit event OpenUsage should send its single reminder. The stored values are
/// symbolic rather than durations so both reminder preferences remain stable if display copy changes
/// later.
enum RateLimitReminderLeadTime: String, CaseIterable, Codable, Hashable, Sendable {
    case twentyFourHours
    case twelveHours
    case oneHour
    case tenMinutes

    /// A reminder is opt-in by including this value in a stored set; no `.off` case avoids a sentinel
    /// that could disagree with the actual selection.
    var duration: TimeInterval {
        switch self {
        case .twentyFourHours: return 24 * 60 * 60
        case .twelveHours: return 12 * 60 * 60
        case .oneHour: return 60 * 60
        case .tenMinutes: return 10 * 60
        }
    }

    /// Menu-picker copy stays Title Case, while `durationDescription` gives notification bodies natural
    /// sentence case without making presentation code reimplement the same mapping.
    var label: String {
        switch self {
        case .twentyFourHours: return "24 Hours"
        case .twelveHours: return "12 Hours"
        case .oneHour: return "1 Hour"
        case .tenMinutes: return "10 Minutes"
        }
    }

    var durationDescription: String {
        switch self {
        case .twentyFourHours: return "24 hours"
        case .twelveHours: return "12 hours"
        case .oneHour: return "1 hour"
        case .tenMinutes: return "10 minutes"
        }
    }

    /// Compact menu copy keeps a multi-selection summary short enough for the narrow popover row.
    var shortLabel: String {
        switch self {
        case .twentyFourHours: return "24h"
        case .twelveHours: return "12h"
        case .oneHour: return "1h"
        case .tenMinutes: return "10m"
        }
    }
}

/// The supported reset-period groups for upcoming-window reminders. Providers supply raw reset times and
/// period lengths, while this user-facing vocabulary keeps Settings simple and applies consistently across
/// Claude, Codex, Cursor, and any future provider with the same kind of window.
enum RateLimitResetScope: String, CaseIterable, Hashable, Sendable {
    case session
    case weekly
    case monthly

    var label: String {
        switch self {
        case .session: return "Session"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        }
    }

    /// A session is normally a short, five-hour-style window. Do not offer 12- or 24-hour alerts that
    /// cannot be reached before it resets; longer weekly and monthly windows can use every lead time.
    var availableReminderLeadTimes: [RateLimitReminderLeadTime] {
        switch self {
        case .session: return [.oneHour, .tenMinutes]
        case .weekly, .monthly: return RateLimitReminderLeadTime.allCases
        }
    }

    /// Notification copy reads more naturally in sentence case than the Title Case Settings label.
    var notificationDescription: String { label.lowercased() }
}

/// User preferences for quota pace notifications, reset-credit expiry reminders, and upcoming reset
/// windows. All default OFF; the app requests notification authorization the first time a setting is
/// turned on, so a fresh install stays quiet until the user opts in.
///
/// Persisted in `UserDefaults` (each key independently, with an unset key disabled). `@Observable` lets
/// the Settings controls and `WidgetDataStore` evaluation read live values.
@MainActor
@Observable
final class NotificationSettingsStore {
    private let defaults: UserDefaults

    /// The app composition root uses this to evaluate the latest visible metrics immediately after a
    /// person changes a notification choice, instead of waiting for the next periodic refresh.
    @ObservationIgnored var onSettingsChanged: (@MainActor () -> Void)?

    private static let underTenKey = "openusage.notifications.underTenPercent"
    private static let healthyToCloseKey = "openusage.notifications.healthyToClose"
    private static let closeToRunningOutKey = "openusage.notifications.closeToRunningOut"
    private static let resetExpiryReminderLeadTimeKey = "openusage.notifications.resetExpiryReminderLeadTime"
    private static let upcomingSessionResetReminderLeadTimeKey = "openusage.notifications.upcomingSessionResetReminderLeadTime"
    private static let upcomingWeeklyResetReminderLeadTimeKey = "openusage.notifications.upcomingWeeklyResetReminderLeadTime"
    private static let upcomingMonthlyResetReminderLeadTimeKey = "openusage.notifications.upcomingMonthlyResetReminderLeadTime"

    /// Alert the first time a metric drops under 10% remaining for the period.
    var underTenPercent: Bool {
        didSet {
            guard underTenPercent != oldValue else { return }
            defaults.set(underTenPercent, forKey: Self.underTenKey)
            onSettingsChanged?()
        }
    }

    /// Alert when pace worsens from healthy (blue) to close-to-limit (yellow).
    var healthyToClose: Bool {
        didSet {
            guard healthyToClose != oldValue else { return }
            defaults.set(healthyToClose, forKey: Self.healthyToCloseKey)
            onSettingsChanged?()
        }
    }

    /// Alert when pace worsens from close-to-limit (yellow) to running-out (red).
    var closeToRunningOut: Bool {
        didSet {
            guard closeToRunningOut != oldValue else { return }
            defaults.set(closeToRunningOut, forKey: Self.closeToRunningOutKey)
            onSettingsChanged?()
        }
    }

    /// Send one reminder for each selected lead time when a Codex rate-limit reset credit approaches.
    /// An empty set is the default, so an update never starts notifying people without an explicit choice.
    var resetExpiryReminderLeadTimes: Set<RateLimitReminderLeadTime> {
        didSet {
            guard resetExpiryReminderLeadTimes != oldValue else { return }
            Self.persistReminderLeadTimes(
                resetExpiryReminderLeadTimes,
                defaults: defaults,
                key: Self.resetExpiryReminderLeadTimeKey
            )
            onSettingsChanged?()
        }
    }

    /// Session windows are intentionally independent: a common five-hour session cannot use a 24-hour
    /// heads-up, while a person can still want that early warning for a weekly reset.
    var upcomingSessionResetReminderLeadTimes: Set<RateLimitReminderLeadTime> {
        didSet {
            guard upcomingSessionResetReminderLeadTimes != oldValue else { return }
            Self.persistReminderLeadTimes(
                upcomingSessionResetReminderLeadTimes,
                defaults: defaults,
                key: Self.upcomingSessionResetReminderLeadTimeKey
            )
            onSettingsChanged?()
        }
    }

    /// Weekly reset lead times have their own set so enabling a short session reminder cannot also create
    /// a long weekly reminder the person did not ask for.
    var upcomingWeeklyResetReminderLeadTimes: Set<RateLimitReminderLeadTime> {
        didSet {
            guard upcomingWeeklyResetReminderLeadTimes != oldValue else { return }
            Self.persistReminderLeadTimes(
                upcomingWeeklyResetReminderLeadTimes,
                defaults: defaults,
                key: Self.upcomingWeeklyResetReminderLeadTimeKey
            )
            onSettingsChanged?()
        }
    }

    /// Monthly reset lead times are stored separately for billing-cycle windows such as Cursor's.
    var upcomingMonthlyResetReminderLeadTimes: Set<RateLimitReminderLeadTime> {
        didSet {
            guard upcomingMonthlyResetReminderLeadTimes != oldValue else { return }
            Self.persistReminderLeadTimes(
                upcomingMonthlyResetReminderLeadTimes,
                defaults: defaults,
                key: Self.upcomingMonthlyResetReminderLeadTimeKey
            )
            onSettingsChanged?()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.underTenPercent = defaults.bool(forKey: Self.underTenKey, default: false)
        self.healthyToClose = defaults.bool(forKey: Self.healthyToCloseKey, default: false)
        self.closeToRunningOut = defaults.bool(forKey: Self.closeToRunningOutKey, default: false)
        self.resetExpiryReminderLeadTimes = Self.reminderLeadTimes(
            defaults: defaults,
            key: Self.resetExpiryReminderLeadTimeKey
        )
        self.upcomingSessionResetReminderLeadTimes = Self.reminderLeadTimes(
            defaults: defaults,
            key: Self.upcomingSessionResetReminderLeadTimeKey
        ).intersection(Set(RateLimitResetScope.session.availableReminderLeadTimes))
        self.upcomingWeeklyResetReminderLeadTimes = Self.reminderLeadTimes(
            defaults: defaults,
            key: Self.upcomingWeeklyResetReminderLeadTimeKey
        )
        self.upcomingMonthlyResetReminderLeadTimes = Self.reminderLeadTimes(
            defaults: defaults,
            key: Self.upcomingMonthlyResetReminderLeadTimeKey
        )
    }

    /// The per-milestone toggles as the pure logic consumes them.
    var toggles: PaceNotificationToggles {
        PaceNotificationToggles(
            underTenPercent: underTenPercent,
            healthyToClose: healthyToClose,
            closeToRunningOut: closeToRunningOut
        )
    }

    /// The evaluator reads one lead-time set per named reset period, which prevents a Session choice from
    /// leaking into a Weekly or Monthly notification.
    var upcomingResetLeadTimesByScope: [RateLimitResetScope: Set<RateLimitReminderLeadTime>] {
        [
            .session: upcomingSessionResetReminderLeadTimes.intersection(
                Set(RateLimitResetScope.session.availableReminderLeadTimes)
            ),
            .weekly: upcomingWeeklyResetReminderLeadTimes,
            .monthly: upcomingMonthlyResetReminderLeadTimes
        ]
    }

    /// No selected reset-type lead time means Limit Reset cannot produce a notification, so it should not
    /// trigger a needless macOS permission prompt or leave the Settings warning visible.
    var hasUpcomingResetReminderEnabled: Bool {
        upcomingResetLeadTimesByScope.values.contains { !$0.isEmpty }
    }

    /// True when at least one notification setting is on — used to decide whether to request
    /// authorization and whether the Settings permission notice should show. Turning every pace trigger
    /// off and choosing no Credit Reset Expiry or Limit Reset reminder silences everything.
    var anyEnabled: Bool {
        underTenPercent
            || healthyToClose
            || closeToRunningOut
            || !resetExpiryReminderLeadTimes.isEmpty
            || hasUpcomingResetReminderEnabled
    }

    /// Reads a list from the multi-select format, while accepting the previous single-string value so a
    /// person who already chose one lead time keeps that reminder when the control becomes multi-select.
    private static func reminderLeadTimes(defaults: UserDefaults, key: String) -> Set<RateLimitReminderLeadTime> {
        let rawValues = defaults.stringArray(forKey: key)
            ?? defaults.string(forKey: key).map { [$0] }
            ?? []
        return Set(rawValues.compactMap { RateLimitReminderLeadTime(rawValue: $0) })
    }

    /// Persist a stable array in declaration order so a settings change produces deterministic storage and
    /// the menu can render the same order every time it is reopened.
    private static func persistReminderLeadTimes(
        _ leadTimes: Set<RateLimitReminderLeadTime>,
        defaults: UserDefaults,
        key: String
    ) {
        let ordered = RateLimitReminderLeadTime.allCases.filter { leadTimes.contains($0) }
        defaults.set(ordered.map(\.rawValue), forKey: key)
    }
}

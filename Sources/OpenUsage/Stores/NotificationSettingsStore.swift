import Foundation
import Observation

/// How far before a Codex rate-limit reset credit expires OpenUsage should send its single reminder. The
/// stored values are symbolic rather than durations so the preference remains stable if display copy
/// changes later.
enum ResetExpiryReminderLeadTime: String, CaseIterable, Hashable, Sendable {
    case off
    case twentyFourHours
    case twelveHours
    case oneHour
    case tenMinutes

    /// `nil` intentionally represents the opt-out choice, letting the evaluator skip it without a
    /// second Boolean preference that could disagree with the selected duration.
    var duration: TimeInterval? {
        switch self {
        case .off: return nil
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
        case .off: return "Off"
        case .twentyFourHours: return "24 Hours"
        case .twelveHours: return "12 Hours"
        case .oneHour: return "1 Hour"
        case .tenMinutes: return "10 Minutes"
        }
    }

    var durationDescription: String {
        switch self {
        case .off: return ""
        case .twentyFourHours: return "24 hours"
        case .twelveHours: return "12 hours"
        case .oneHour: return "1 hour"
        case .tenMinutes: return "10 minutes"
        }
    }
}

/// User preferences for quota pace notifications and rate-limit-reset expiry reminders. All default OFF;
/// the app requests notification authorization the first time a setting is turned on, so a fresh install
/// stays quiet until the user opts in.
///
/// Persisted in `UserDefaults` (each key independently, with an unset key disabled). `@Observable` lets
/// the Settings controls and `WidgetDataStore` evaluation read live values.
@MainActor
@Observable
final class NotificationSettingsStore {
    private let defaults: UserDefaults

    private static let underTenKey = "openusage.notifications.underTenPercent"
    private static let healthyToCloseKey = "openusage.notifications.healthyToClose"
    private static let closeToRunningOutKey = "openusage.notifications.closeToRunningOut"
    private static let resetExpiryReminderLeadTimeKey = "openusage.notifications.resetExpiryReminderLeadTime"

    /// Alert the first time a metric drops under 10% remaining for the period.
    var underTenPercent: Bool {
        didSet { defaults.set(underTenPercent, forKey: Self.underTenKey) }
    }

    /// Alert when pace worsens from healthy (blue) to close-to-limit (yellow).
    var healthyToClose: Bool {
        didSet { defaults.set(healthyToClose, forKey: Self.healthyToCloseKey) }
    }

    /// Alert when pace worsens from close-to-limit (yellow) to running-out (red).
    var closeToRunningOut: Bool {
        didSet { defaults.set(closeToRunningOut, forKey: Self.closeToRunningOutKey) }
    }

    /// Send one reminder when a Codex rate-limit reset credit enters this lead-time window. `.off` is the
    /// default so an update never starts notifying people who have not explicitly chosen a reminder.
    var resetExpiryReminderLeadTime: ResetExpiryReminderLeadTime {
        didSet { defaults.set(resetExpiryReminderLeadTime.rawValue, forKey: Self.resetExpiryReminderLeadTimeKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.underTenPercent = defaults.bool(forKey: Self.underTenKey, default: false)
        self.healthyToClose = defaults.bool(forKey: Self.healthyToCloseKey, default: false)
        self.closeToRunningOut = defaults.bool(forKey: Self.closeToRunningOutKey, default: false)
        self.resetExpiryReminderLeadTime = defaults.enumValue(
            forKey: Self.resetExpiryReminderLeadTimeKey,
            default: .off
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

    /// True when at least one notification setting is on — used to decide whether to request
    /// authorization and whether the Settings permission notice should show. Turning every pace trigger
    /// off and choosing no reset-expiry reminder silences everything.
    var anyEnabled: Bool {
        underTenPercent || healthyToClose || closeToRunningOut || resetExpiryReminderLeadTime != .off
    }
}

import Foundation

/// Configurable idle timeout before Hush unloads the speech model from memory to save RAM.
/// Mirrors Handy's `ModelUnloadTimeout` policy.
enum ModelUnloadTimeout: String, CaseIterable, Identifiable, Codable, Sendable {
    case never
    case immediately
    case min2
    case min5
    case min10
    case min15
    case hour1

    var id: String { rawValue }

    static let defaultValue: ModelUnloadTimeout = .min5

    var displayName: String {
        switch self {
        case .never: return "Never"
        case .immediately: return "Immediately after dictation"
        case .min2: return "After 2 minutes"
        case .min5: return "After 5 minutes"
        case .min10: return "After 10 minutes"
        case .min15: return "After 15 minutes"
        case .hour1: return "After 1 hour"
        }
    }

    /// Idle limit in seconds, or `nil` for `.never`. `.immediately` returns `0` and is handled post-dictation.
    var timeoutSeconds: TimeInterval? {
        switch self {
        case .never: return nil
        case .immediately: return 0
        case .min2: return 2 * 60
        case .min5: return 5 * 60
        case .min10: return 10 * 60
        case .min15: return 15 * 60
        case .hour1: return 60 * 60
        }
    }
}

/// Configurable retention period for saved `.wav` recordings attached to Recent dictations.
/// Starred/favorite entries are always protected from automatic cleanup.
enum RecordingRetentionPeriod: String, CaseIterable, Identifiable, Codable, Sendable {
    case never
    case preserveLimit
    case days3
    case weeks2
    case months3

    var id: String { rawValue }

    static let defaultValue: RecordingRetentionPeriod = .weeks2

    var displayName: String {
        switch self {
        case .never: return "Don't save audio"
        case .preserveLimit: return "Keep with history"
        case .days3: return "3 days"
        case .weeks2: return "2 weeks"
        case .months3: return "3 months"
        }
    }

    /// Whether new dictations should save a `.wav` file for playback.
    var shouldSaveAudio: Bool {
        self != .never
    }

    /// Age threshold in seconds for automatic deletion of non-favorite recordings, or `nil` if kept indefinitely.
    var maxAgeSeconds: TimeInterval? {
        switch self {
        case .never: return 0
        case .preserveLimit: return nil
        case .days3: return 3 * 86_400
        case .weeks2: return 14 * 86_400
        case .months3: return 90 * 86_400
        }
    }
}

/// User-facing shortcut activation mode preference.
enum ShortcutActivationPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case toggle
    case hold

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .toggle: return "Press to toggle"
        case .hold: return "Hold to talk"
        }
    }

    var description: String {
        switch self {
        case .toggle: return "Press once to start listening, and press again to finish."
        case .hold: return "Hold your shortcut while speaking, and release to finish."
        }
    }

    var triggerMode: HotkeyTriggerMode {
        switch self {
        case .toggle: return .toggle
        case .hold: return .hold
        }
    }
}

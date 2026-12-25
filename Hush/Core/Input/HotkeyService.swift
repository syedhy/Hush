import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Observation
import os

/// Supported global push-to-talk hotkey configurations.
enum HotkeyTrigger: Codable, Equatable, Hashable, Sendable {
    case keyCombo(keyCode: UInt16, modifiers: HotkeyModifiers)
    case modifierOnly(keyCode: UInt16, modifier: HotkeyModifiers)

    static let optionSpace = HotkeyTrigger.keyCombo(
        keyCode: UInt16(kVK_Space),
        modifiers: .option
    )
    static let rightCommand = HotkeyTrigger.modifierOnly(
        keyCode: UInt16(kVK_RightCommand),
        modifier: .command
    )
    static let rightOption = HotkeyTrigger.modifierOnly(
        keyCode: UInt16(kVK_RightOption),
        modifier: .option
    )
    static let fn = HotkeyTrigger.modifierOnly(
        keyCode: UInt16(kVK_Function),
        modifier: .fn
    )

    var requiredModifiers: HotkeyModifiers {
        switch self {
        case let .keyCombo(_, modifiers):
            return modifiers.intersection(.relevantMask)
        case let .modifierOnly(_, modifier):
            return modifier.intersection(.relevantMask)
        }
    }

    var binding: HotkeyBinding? {
        switch self {
        case let .keyCombo(keyCode, modifiers):
            return HotkeyBinding(keyCode: keyCode, modifiers: modifiers)
        case .modifierOnly:
            return nil
        }
    }

    var keySymbols: [String] {
        switch self {
        case let .keyCombo(keyCode, modifiers):
            return modifiers.intersection(.relevantMask).symbols + [HotkeyValidation.keyDisplayName(for: keyCode)]
        case let .modifierOnly(keyCode, _):
            return [HotkeyValidation.keyDisplayName(for: keyCode)]
        }
    }

    var displayString: String {
        keySymbols.joined(separator: " ")
    }
}

/// Modifier flags normalized to the subset relevant for global hotkey matching.
struct HotkeyModifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt64

    static let command = HotkeyModifiers(rawValue: CGEventFlags.maskCommand.rawValue)
    static let option = HotkeyModifiers(rawValue: CGEventFlags.maskAlternate.rawValue)
    static let control = HotkeyModifiers(rawValue: CGEventFlags.maskControl.rawValue)
    static let shift = HotkeyModifiers(rawValue: CGEventFlags.maskShift.rawValue)
    static let fn = HotkeyModifiers(rawValue: CGEventFlags.maskSecondaryFn.rawValue)

    static let relevantMask: HotkeyModifiers = [.command, .option, .control, .shift, .fn]

    /// Ordered macOS modifier glyphs (`⌃`, `⌥`, `⇧`, `⌘`, `Fn`).
    var symbols: [String] {
        var result: [String] = []
        if contains(.control) { result.append("⌃") }
        if contains(.option) { result.append("⌥") }
        if contains(.shift) { result.append("⇧") }
        if contains(.command) { result.append("⌘") }
        if contains(.fn) { result.append("Fn") }
        return result
    }

    static func from(_ flags: NSEvent.ModifierFlags) -> HotkeyModifiers {
        var result: HotkeyModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.function) { result.insert(.fn) }
        return result
    }
}

/// Serializable global keyboard shortcut binding used for customizable primary dictation
/// and optional Quick Rewrite shortcuts.
struct HotkeyBinding: Codable, Equatable, Hashable, Sendable {
    let keyCode: UInt16
    let modifiers: HotkeyModifiers

    static let defaultPrimary = HotkeyBinding(
        keyCode: UInt16(kVK_Space),
        modifiers: .option
    )

    static let suggestedRewrite = HotkeyBinding(
        keyCode: UInt16(kVK_ANSI_R),
        modifiers: [.option, .shift]
    )

    init(keyCode: UInt16, modifiers: HotkeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(.relevantMask)
    }

    init(keyCode: UInt16, eventModifiers: NSEvent.ModifierFlags) {
        self.init(keyCode: keyCode, modifiers: HotkeyModifiers.from(eventModifiers))
    }

    init?(trigger: HotkeyTrigger) {
        guard case let .keyCombo(keyCode, modifiers) = trigger else { return nil }
        self.init(keyCode: keyCode, modifiers: modifiers)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKeyCode = try container.decode(UInt16.self, forKey: .keyCode)
        let decodedModifiers = try container.decode(HotkeyModifiers.self, forKey: .modifiers)
        self.init(keyCode: decodedKeyCode, modifiers: decodedModifiers)
    }

    var normalizedModifiers: HotkeyModifiers {
        modifiers.intersection(.relevantMask)
    }

    var trigger: HotkeyTrigger {
        .keyCombo(keyCode: keyCode, modifiers: normalizedModifiers)
    }

    var modifierSymbols: [String] {
        normalizedModifiers.symbols
    }

    var keyDisplayName: String {
        HotkeyValidation.keyDisplayName(for: keyCode)
    }

    var displayParts: [String] {
        modifierSymbols + [keyDisplayName]
    }

    /// Human-readable shortcut label, e.g. `"⌥ Space"` or `"⌥ ⇧ R"`.
    var displayString: String {
        displayParts.joined(separator: " ")
    }

    var isFunctionKey: Bool {
        HotkeyValidation.isFunctionKey(keyCode)
    }
}

/// Human-readable validation failures for customizable global shortcuts.
enum HotkeyValidationError: LocalizedError, Equatable, Sendable {
    case escapeReserved
    case modifierRequired
    case systemReserved(shortcut: String, reason: String)
    case conflictsWithPrimary(shortcut: String)
    case conflictsWithRewrite(shortcut: String)

    var errorDescription: String? {
        switch self {
        case .escapeReserved:
            return "Escape is reserved to cancel and copy your dictation."
        case .modifierRequired:
            return "Include a modifier key (⌃, ⌥, ⇧, or ⌘), or pick a function key (F1–F20)."
        case let .systemReserved(shortcut, reason):
            return "\(shortcut) is reserved by macOS (\(reason)). Try another shortcut."
        case let .conflictsWithPrimary(shortcut):
            return "\(shortcut) is already used for dictation."
        case let .conflictsWithRewrite(shortcut):
            return "\(shortcut) is already used for Quick Rewrite."
        }
    }
}

/// Validation, conflict checking, matching, and keycap formatting helpers for `HotkeyBinding`.
enum HotkeyValidation {
    enum Role: Equatable, Sendable {
        case primary
        case rewrite
    }

    private static let functionKeyCodes: Set<UInt16> = [
        UInt16(kVK_F1), UInt16(kVK_F2), UInt16(kVK_F3), UInt16(kVK_F4),
        UInt16(kVK_F5), UInt16(kVK_F6), UInt16(kVK_F7), UInt16(kVK_F8),
        UInt16(kVK_F9), UInt16(kVK_F10), UInt16(kVK_F11), UInt16(kVK_F12),
        UInt16(kVK_F13), UInt16(kVK_F14), UInt16(kVK_F15), UInt16(kVK_F16),
        UInt16(kVK_F17), UInt16(kVK_F18), UInt16(kVK_F19), UInt16(kVK_F20)
    ]

    private static let reservedShortcuts: [HotkeyBinding: String] = [
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_Q), modifiers: .command): "quits apps",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.command, .shift]): "logs out",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.control, .command]): "locks your Mac",
        HotkeyBinding(keyCode: UInt16(kVK_Tab), modifiers: .command): "switches apps",
        HotkeyBinding(keyCode: UInt16(kVK_Space), modifiers: .command): "opens Spotlight",
        HotkeyBinding(keyCode: UInt16(kVK_Space), modifiers: .control): "switches input sources",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_W), modifiers: .command): "closes windows",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_H), modifiers: .command): "hides apps",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_M), modifiers: .command): "minimizes windows",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_C), modifiers: .command): "copies text",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_V), modifiers: .command): "pastes text",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_X), modifiers: .command): "cuts text",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_Z), modifiers: .command): "undoes edits",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_A), modifiers: .command): "selects all",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_3), modifiers: [.command, .shift]): "takes a screenshot",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_4), modifiers: [.command, .shift]): "takes a screenshot",
        HotkeyBinding(keyCode: UInt16(kVK_ANSI_5), modifiers: [.command, .shift]): "opens screenshot tools"
    ]

    static func validate(
        _ binding: HotkeyBinding,
        role: Role = .primary,
        conflictingWith other: HotkeyBinding? = nil
    ) -> Result<HotkeyBinding, HotkeyValidationError> {
        let normalized = HotkeyBinding(keyCode: binding.keyCode, modifiers: binding.modifiers)

        if isEscapeKey(keyCode: normalized.keyCode) {
            return .failure(.escapeReserved)
        }

        if normalized.normalizedModifiers.isEmpty && !normalized.isFunctionKey {
            return .failure(.modifierRequired)
        }

        if let reason = reservedShortcuts[normalized] {
            return .failure(.systemReserved(shortcut: normalized.displayString, reason: reason))
        }

        if let other {
            let normalizedOther = HotkeyBinding(keyCode: other.keyCode, modifiers: other.modifiers)
            if normalized == normalizedOther {
                switch role {
                case .primary:
                    return .failure(.conflictsWithRewrite(shortcut: normalized.displayString))
                case .rewrite:
                    return .failure(.conflictsWithPrimary(shortcut: normalized.displayString))
                }
            }
        }

        return .success(normalized)
    }

    static func isFunctionKey(_ keyCode: UInt16) -> Bool {
        functionKeyCodes.contains(keyCode)
    }

    static func isEscapeKey(keyCode: UInt16) -> Bool {
        keyCode == UInt16(kVK_Escape)
    }

    static func matches(
        binding: HotkeyBinding,
        keyCode: UInt16,
        modifiers: HotkeyModifiers
    ) -> Bool {
        keyCode == binding.keyCode
            && modifiers.intersection(.relevantMask) == binding.normalizedModifiers
    }

    static func modifierSymbols(for modifiers: HotkeyModifiers) -> [String] {
        modifiers.intersection(.relevantMask).symbols
    }

    static func keyDisplayName(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_Space: "Space"
        case kVK_Return: "Return"
        case kVK_Tab: "Tab"
        case kVK_Delete: "Delete"
        case kVK_ForwardDelete: "Fwd Del"
        case kVK_Escape: "Esc"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_UpArrow: "↑"
        case kVK_DownArrow: "↓"
        case kVK_Home: "Home"
        case kVK_End: "End"
        case kVK_PageUp: "Page Up"
        case kVK_PageDown: "Page Down"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        case kVK_F13: "F13"
        case kVK_F14: "F14"
        case kVK_F15: "F15"
        case kVK_F16: "F16"
        case kVK_F17: "F17"
        case kVK_F18: "F18"
        case kVK_F19: "F19"
        case kVK_F20: "F20"
        case kVK_ANSI_A: "A"
        case kVK_ANSI_B: "B"
        case kVK_ANSI_C: "C"
        case kVK_ANSI_D: "D"
        case kVK_ANSI_E: "E"
        case kVK_ANSI_F: "F"
        case kVK_ANSI_G: "G"
        case kVK_ANSI_H: "H"
        case kVK_ANSI_I: "I"
        case kVK_ANSI_J: "J"
        case kVK_ANSI_K: "K"
        case kVK_ANSI_L: "L"
        case kVK_ANSI_M: "M"
        case kVK_ANSI_N: "N"
        case kVK_ANSI_O: "O"
        case kVK_ANSI_P: "P"
        case kVK_ANSI_Q: "Q"
        case kVK_ANSI_R: "R"
        case kVK_ANSI_S: "S"
        case kVK_ANSI_T: "T"
        case kVK_ANSI_U: "U"
        case kVK_ANSI_V: "V"
        case kVK_ANSI_W: "W"
        case kVK_ANSI_X: "X"
        case kVK_ANSI_Y: "Y"
        case kVK_ANSI_Z: "Z"
        case kVK_ANSI_0: "0"
        case kVK_ANSI_1: "1"
        case kVK_ANSI_2: "2"
        case kVK_ANSI_3: "3"
        case kVK_ANSI_4: "4"
        case kVK_ANSI_5: "5"
        case kVK_ANSI_6: "6"
        case kVK_ANSI_7: "7"
        case kVK_ANSI_8: "8"
        case kVK_ANSI_9: "9"
        case kVK_ANSI_Minus: "-"
        case kVK_ANSI_Equal: "="
        case kVK_ANSI_LeftBracket: "["
        case kVK_ANSI_RightBracket: "]"
        case kVK_ANSI_Quote: "'"
        case kVK_ANSI_Semicolon: ";"
        case kVK_ANSI_Backslash: "\\"
        case kVK_ANSI_Comma: ","
        case kVK_ANSI_Slash: "/"
        case kVK_ANSI_Period: "."
        case kVK_ANSI_Grave: "`"
        case kVK_RightCommand: "Right ⌘"
        case kVK_Command: "Left ⌘"
        case kVK_RightOption: "Right ⌥"
        case kVK_Option: "Left ⌥"
        case kVK_RightControl: "Right ⌃"
        case kVK_Control: "Left ⌃"
        case kVK_RightShift: "Right ⇧"
        case kVK_Shift: "Left ⇧"
        case kVK_Function: "Fn"
        default: "Key \(keyCode)"
        }
    }
}

/// Operating mode for the global dictation hotkey.
enum HotkeyTriggerMode: Equatable, Sendable {
    /// First press starts dictation; releasing keys does not stop it; second press finishes & pastes.
    case toggle
    /// Holding the shortcut records; releasing the shortcut finishes & pastes.
    case hold
}

/// Reason a push-to-talk hold ended.
enum HotkeyReleaseReason: Equatable, Sendable {
    case normal
    case modifierReleased
    case watchdogRecovery
    case systemSleepOrLock
    case tapReconfigured
}

/// Semantic hotkey events emitted on `@MainActor` by `HotkeyService`.
enum HotkeyEvent: Equatable, Sendable {
    case pressed(trigger: HotkeyTrigger, receivedAt: ContinuousClock.Instant)
    case released(trigger: HotkeyTrigger, reason: HotkeyReleaseReason, receivedAt: ContinuousClock.Instant)
    case cancelledByEscape(receivedAt: ContinuousClock.Instant)
}

/// Event tap operating mode.
enum HotkeyTapMode: Equatable, Sendable {
    /// `.defaultTap` — intercepts and swallows matching hotkey/cancel events (requires Accessibility).
    case activeFilter
    /// `.listenOnly` — passive observation fallback; cannot swallow keys (requires Input Monitoring).
    case listenOnly
}

/// Observable lifecycle state of `HotkeyService`.
enum HotkeyServiceState: Equatable, Sendable {
    case stopped
    case permissionRequired(accessibility: Bool, inputMonitoring: Bool)
    case active(mode: HotkeyTapMode, isPressed: Bool)
    case failed(String)
}

/// Controlling interface for global push-to-talk hotkey monitoring.
@MainActor
protocol HotkeyControlling: AnyObject, AppResource {
    var state: HotkeyServiceState { get }
    var trigger: HotkeyTrigger { get set }
    var triggerMode: HotkeyTriggerMode { get set }
    var isDictationActive: Bool { get set }
    var blockReturnWhileLiveTyping: Bool { get set }
    var activeTargetPID: pid_t? { get set }
    var shouldCaptureEscape: (@Sendable () -> Bool)? { get set }
    var onManualKeyboardEdit: (@MainActor () -> Void)? { get set }
    var events: AsyncStream<HotkeyEvent> { get }
    func startIfAuthorized(allowListenOnlyFallback: Bool)
    func refreshPermissionsAndTap()
    func stopAndCleanUp()
}

extension HotkeyControlling {
    var binding: HotkeyBinding? { trigger.binding }
    var rewriteBinding: HotkeyBinding? { nil }
    var activeTargetPID: pid_t? {
        get { nil }
        set {}
    }
    var blockReturnWhileLiveTyping: Bool {
        get { false }
        set {}
    }
    var shouldCaptureEscape: (@Sendable () -> Bool)? {
        get { nil }
        set {}
    }
    var onManualKeyboardEdit: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
    var onRewriteShortcut: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }

    @discardableResult
    func updateBinding(_ newBinding: HotkeyBinding) -> Result<HotkeyBinding, HotkeyValidationError> {
        let validation = HotkeyValidation.validate(newBinding, role: .primary, conflictingWith: rewriteBinding)
        if case let .success(validated) = validation {
            trigger = validated.trigger
        }
        return validation
    }

    @discardableResult
    func updateRewriteBinding(_ newBinding: HotkeyBinding?) -> Result<HotkeyBinding?, HotkeyValidationError> {
        guard let newBinding else {
            return .success(nil)
        }
        return HotkeyValidation.validate(newBinding, role: .rewrite, conflictingWith: trigger.binding)
            .map { Optional($0) }
    }

    func clearRewriteBinding() {
        _ = updateRewriteBinding(nil)
    }

    func resetBindingToDefault() {
        _ = updateBinding(.defaultPrimary)
    }
}

/// Normalized input event fed into `HotkeyStateMachine`.
struct HotkeyRawEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case keyDown
        case keyUp
        case flagsChanged
        case tapDisabledByTimeout
        case tapDisabledByUserInput
    }

    let kind: Kind
    let keyCode: UInt16
    let modifiers: HotkeyModifiers
    let isAutorepeat: Bool
    let userData: Int64
    let receivedAt: ContinuousClock.Instant

    init(
        kind: Kind,
        keyCode: UInt16 = 0,
        modifiers: HotkeyModifiers = [],
        isAutorepeat: Bool = false,
        userData: Int64 = 0,
        receivedAt: ContinuousClock.Instant = .now
    ) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.isAutorepeat = isAutorepeat
        self.userData = userData
        self.receivedAt = receivedAt
    }
}

/// Deterministic output produced by `HotkeyStateMachine`.
struct HotkeyStateMachineOutput: Equatable, Sendable {
    var shouldSwallow: Bool = false
    var events: [HotkeyEvent] = []
    var didReleasePhysicalKey: Bool = false
    var didTriggerRewrite: Bool = false
    var didDetectManualEdit: Bool = false
    var shouldReenableTap: Bool = false
    var shouldRunRecoveryCheck: Bool = false
    var tapDisabledByUser: Bool = false
}

/// Pure, `Sendable` state machine governing push-to-talk matching, autorepeat filtering,
/// early modifier release swallowing, self-injected event filtering, optional Quick Rewrite
/// shortcut matching, manual keyboard edit detection, and `Esc` gating.
struct HotkeyStateMachine: Sendable {
    /// Magic user-data tag (`"HUSH"`) stamped on synthetic events injected by Hush.
    static let syntheticEventUserData: Int64 = 0x4855_5348
    /// Window during which leftover key autorepeats/keyUp are swallowed after a modifier lifts early.
    static let earlyModifierSwallowWindow: Duration = .milliseconds(500)

    private static let alwaysEditKeyCodes: Set<UInt16> = [
        UInt16(kVK_Delete),
        UInt16(kVK_ForwardDelete),
        UInt16(kVK_Return),
        UInt16(kVK_ANSI_KeypadEnter)
    ]

    private static let navigationKeyCodes: Set<UInt16> = [
        UInt16(kVK_LeftArrow),
        UInt16(kVK_RightArrow),
        UInt16(kVK_UpArrow),
        UInt16(kVK_DownArrow),
        UInt16(kVK_Home),
        UInt16(kVK_End)
    ]

    private static let commandEditShortcutKeyCodes: Set<UInt16> = [
        UInt16(kVK_ANSI_Z),
        UInt16(kVK_ANSI_X),
        UInt16(kVK_ANSI_V),
        UInt16(kVK_ANSI_A)
    ]

    private static let typingKeyCodes: Set<UInt16> = [
        UInt16(kVK_Space),
        UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_B), UInt16(kVK_ANSI_C), UInt16(kVK_ANSI_D),
        UInt16(kVK_ANSI_E), UInt16(kVK_ANSI_F), UInt16(kVK_ANSI_G), UInt16(kVK_ANSI_H),
        UInt16(kVK_ANSI_I), UInt16(kVK_ANSI_J), UInt16(kVK_ANSI_K), UInt16(kVK_ANSI_L),
        UInt16(kVK_ANSI_M), UInt16(kVK_ANSI_N), UInt16(kVK_ANSI_O), UInt16(kVK_ANSI_P),
        UInt16(kVK_ANSI_Q), UInt16(kVK_ANSI_R), UInt16(kVK_ANSI_S), UInt16(kVK_ANSI_T),
        UInt16(kVK_ANSI_U), UInt16(kVK_ANSI_V), UInt16(kVK_ANSI_W), UInt16(kVK_ANSI_X),
        UInt16(kVK_ANSI_Y), UInt16(kVK_ANSI_Z),
        UInt16(kVK_ANSI_0), UInt16(kVK_ANSI_1), UInt16(kVK_ANSI_2), UInt16(kVK_ANSI_3),
        UInt16(kVK_ANSI_4), UInt16(kVK_ANSI_5), UInt16(kVK_ANSI_6), UInt16(kVK_ANSI_7),
        UInt16(kVK_ANSI_8), UInt16(kVK_ANSI_9),
        UInt16(kVK_ANSI_Minus), UInt16(kVK_ANSI_Equal),
        UInt16(kVK_ANSI_LeftBracket), UInt16(kVK_ANSI_RightBracket),
        UInt16(kVK_ANSI_Quote), UInt16(kVK_ANSI_Semicolon),
        UInt16(kVK_ANSI_Backslash), UInt16(kVK_ANSI_Comma),
        UInt16(kVK_ANSI_Slash), UInt16(kVK_ANSI_Period),
        UInt16(kVK_ANSI_Grave), UInt16(kVK_ISO_Section),
        UInt16(kVK_ANSI_Keypad0), UInt16(kVK_ANSI_Keypad1), UInt16(kVK_ANSI_Keypad2),
        UInt16(kVK_ANSI_Keypad3), UInt16(kVK_ANSI_Keypad4), UInt16(kVK_ANSI_Keypad5),
        UInt16(kVK_ANSI_Keypad6), UInt16(kVK_ANSI_Keypad7), UInt16(kVK_ANSI_Keypad8),
        UInt16(kVK_ANSI_Keypad9), UInt16(kVK_ANSI_KeypadDecimal),
        UInt16(kVK_ANSI_KeypadMultiply), UInt16(kVK_ANSI_KeypadPlus),
        UInt16(kVK_ANSI_KeypadClear), UInt16(kVK_ANSI_KeypadDivide),
        UInt16(kVK_ANSI_KeypadMinus), UInt16(kVK_ANSI_KeypadEquals)
    ]

    /// Returns `true` when the key-down event represents manual typing, navigation, or editing
    /// inside a text field (excluding Hush/system shortcuts like `⌘C`, `⌘Space`, `⌘Tab`, `⌃Arrow`, and `Esc`).
    static func isManualEditKey(keyCode: UInt16, modifiers: HotkeyModifiers) -> Bool {
        if HotkeyValidation.isEscapeKey(keyCode: keyCode) {
            return false
        }
        let masked = modifiers.intersection(.relevantMask)
        if alwaysEditKeyCodes.contains(keyCode) {
            return true
        }
        if keyCode == UInt16(kVK_Tab) {
            return !masked.contains(.command) && !masked.contains(.control)
        }
        if navigationKeyCodes.contains(keyCode) {
            return !masked.contains(.control)
        }
        if masked.contains(.command) {
            return !masked.contains(.control) && commandEditShortcutKeyCodes.contains(keyCode)
        }
        if masked.contains(.control) {
            return false
        }
        return typingKeyCodes.contains(keyCode)
    }

    private(set) var trigger: HotkeyTrigger
    private(set) var triggerMode: HotkeyTriggerMode
    private(set) var rewriteBinding: HotkeyBinding?
    var isDictationActive: Bool
    var shouldCaptureEscape: (@Sendable () -> Bool)?
    var shouldDetectManualEdit: (@Sendable () -> Bool)?
    private(set) var isPressed: Bool = false

    private var activeComboKeyCode: UInt16?
    private var swallowingReleasedKeyCode: UInt16?
    private var swallowingKeyUpDeadline: ContinuousClock.Instant?
    private var swallowingEscapeKeyUpUntil: ContinuousClock.Instant?
    private var isRewriteKeyHeld: Bool = false
    private var swallowingRewriteKeyCode: UInt16?
    private var swallowingRewriteKeyUpDeadline: ContinuousClock.Instant?

    init(
        trigger: HotkeyTrigger = .optionSpace,
        triggerMode: HotkeyTriggerMode = .toggle,
        rewriteBinding: HotkeyBinding? = nil,
        isDictationActive: Bool = false,
        shouldCaptureEscape: (@Sendable () -> Bool)? = nil,
        shouldDetectManualEdit: (@Sendable () -> Bool)? = nil
    ) {
        self.trigger = trigger
        self.triggerMode = triggerMode
        self.rewriteBinding = rewriteBinding
        self.isDictationActive = isDictationActive
        self.shouldCaptureEscape = shouldCaptureEscape
        self.shouldDetectManualEdit = shouldDetectManualEdit
    }

    func matchesPrimaryOrRewrite(keyCode: UInt16, modifiers: HotkeyModifiers) -> Bool {
        let masked = modifiers.intersection(.relevantMask)
        if case let .keyCombo(targetKeyCode, requiredModifiers) = trigger,
           keyCode == targetKeyCode,
           masked == requiredModifiers.intersection(.relevantMask) {
            return true
        }
        if let rewriteBinding,
           HotkeyValidation.matches(binding: rewriteBinding, keyCode: keyCode, modifiers: masked) {
            return true
        }
        return false
    }

    mutating func process(
        _ rawEvent: HotkeyRawEvent,
        allowEscapeCapture: Bool? = nil,
        allowManualEditDetection: Bool? = nil
    ) -> HotkeyStateMachineOutput {
        switch rawEvent.kind {
        case .tapDisabledByTimeout:
            return HotkeyStateMachineOutput(
                shouldSwallow: false,
                events: [],
                shouldReenableTap: true,
                shouldRunRecoveryCheck: true
            )
        case .tapDisabledByUserInput:
            return HotkeyStateMachineOutput(
                shouldSwallow: false,
                events: [],
                tapDisabledByUser: true
            )
        case .keyDown, .keyUp, .flagsChanged:
            break
        }

        if rawEvent.userData == Self.syntheticEventUserData {
            return HotkeyStateMachineOutput(shouldSwallow: false)
        }

        expireSwallowWindowsIfNeeded(at: rawEvent.receivedAt)

        let maskedModifiers = rawEvent.modifiers.intersection(.relevantMask)

        if let escapeOutput = handleEscapeIfApplicable(
            rawEvent,
            maskedModifiers: maskedModifiers,
            allowEscapeCapture: allowEscapeCapture
        ) {
            return escapeOutput
        }

        if let leftoverOutput = handlePostEarlyReleaseSwallow(rawEvent, maskedModifiers: maskedModifiers) {
            return leftoverOutput
        }

        if let rewriteOutput = handleRewriteIfApplicable(rawEvent, maskedModifiers: maskedModifiers) {
            return rewriteOutput
        }

        var output: HotkeyStateMachineOutput
        switch trigger {
        case let .keyCombo(targetKeyCode, requiredModifiers):
            output = processKeyCombo(
                rawEvent,
                targetKeyCode: targetKeyCode,
                requiredModifiers: requiredModifiers.intersection(.relevantMask),
                maskedModifiers: maskedModifiers
            )
        case let .modifierOnly(targetKeyCode, requiredModifier):
            output = processModifierOnly(
                rawEvent,
                targetKeyCode: targetKeyCode,
                requiredModifier: requiredModifier.intersection(.relevantMask),
                maskedModifiers: maskedModifiers
            )
        }

        if isDictationActive,
           rawEvent.kind == .keyDown,
           !output.shouldSwallow,
           output.events.isEmpty,
           !output.didTriggerRewrite,
           !matchesPrimaryOrRewrite(keyCode: rawEvent.keyCode, modifiers: maskedModifiers),
           Self.isManualEditKey(keyCode: rawEvent.keyCode, modifiers: maskedModifiers),
           allowManualEditDetection ?? (shouldDetectManualEdit?() ?? true) {
            output.didDetectManualEdit = true
        }

        return output
    }

    mutating func forceRelease(
        reason: HotkeyReleaseReason,
        at timestamp: ContinuousClock.Instant = .now
    ) -> HotkeyEvent? {
        guard isPressed else { return nil }
        isPressed = false
        activeComboKeyCode = nil
        swallowingReleasedKeyCode = nil
        swallowingKeyUpDeadline = nil
        guard triggerMode == .hold else { return nil }
        return .released(trigger: trigger, reason: reason, receivedAt: timestamp)
    }

    mutating func updateTrigger(
        _ newTrigger: HotkeyTrigger,
        at timestamp: ContinuousClock.Instant = .now
    ) -> HotkeyEvent? {
        guard newTrigger != trigger else { return nil }
        let releaseEvent = forceRelease(reason: .tapReconfigured, at: timestamp)
        trigger = newTrigger
        swallowingReleasedKeyCode = nil
        swallowingKeyUpDeadline = nil
        return releaseEvent
    }

    mutating func updateRewriteBinding(_ newBinding: HotkeyBinding?) {
        guard newBinding != rewriteBinding else { return }
        rewriteBinding = newBinding
        isRewriteKeyHeld = false
        swallowingRewriteKeyCode = nil
        swallowingRewriteKeyUpDeadline = nil
    }

    mutating func updateTriggerMode(
        _ newMode: HotkeyTriggerMode,
        at timestamp: ContinuousClock.Instant = .now
    ) -> HotkeyEvent? {
        guard newMode != triggerMode else { return nil }
        let releaseEvent = forceRelease(reason: .tapReconfigured, at: timestamp)
        triggerMode = newMode
        swallowingReleasedKeyCode = nil
        swallowingKeyUpDeadline = nil
        return releaseEvent
    }

    private mutating func expireSwallowWindowsIfNeeded(at timestamp: ContinuousClock.Instant) {
        if let deadline = swallowingKeyUpDeadline, timestamp >= deadline {
            swallowingReleasedKeyCode = nil
            swallowingKeyUpDeadline = nil
        }
        if let escDeadline = swallowingEscapeKeyUpUntil, timestamp >= escDeadline {
            swallowingEscapeKeyUpUntil = nil
        }
        if let rewriteDeadline = swallowingRewriteKeyUpDeadline, timestamp >= rewriteDeadline {
            swallowingRewriteKeyCode = nil
            swallowingRewriteKeyUpDeadline = nil
        }
    }

    private mutating func handleEscapeIfApplicable(
        _ rawEvent: HotkeyRawEvent,
        maskedModifiers: HotkeyModifiers,
        allowEscapeCapture: Bool?
    ) -> HotkeyStateMachineOutput? {
        guard HotkeyValidation.isEscapeKey(keyCode: rawEvent.keyCode) else { return nil }

        if rawEvent.kind == .keyUp, swallowingEscapeKeyUpUntil != nil {
            swallowingEscapeKeyUpUntil = nil
            return HotkeyStateMachineOutput(shouldSwallow: true)
        }

        guard isDictationActive else { return nil }

        // Never intercept macOS Force Quit (⌘⌥Esc), even if the primary shortcut uses ⌘⌥.
        guard !maskedModifiers.contains([.command, .option]) else { return nil }

        let allowedModifiers = maskedModifiers.subtracting(trigger.requiredModifiers).isEmpty
        guard allowedModifiers else { return nil }

        switch rawEvent.kind {
        case .keyDown:
            let canCapture = allowEscapeCapture ?? (shouldCaptureEscape?() ?? true)
            guard canCapture else {
                return HotkeyStateMachineOutput(shouldSwallow: false)
            }
            if rawEvent.isAutorepeat {
                return HotkeyStateMachineOutput(shouldSwallow: true)
            }
            let wasPressed = isPressed
            if isPressed {
                isPressed = false
                if let comboKeyCode = activeComboKeyCode {
                    swallowingReleasedKeyCode = comboKeyCode
                    swallowingKeyUpDeadline = rawEvent.receivedAt + Self.earlyModifierSwallowWindow
                    activeComboKeyCode = nil
                }
            }
            swallowingEscapeKeyUpUntil = rawEvent.receivedAt + Self.earlyModifierSwallowWindow
            return HotkeyStateMachineOutput(
                shouldSwallow: true,
                events: [.cancelledByEscape(receivedAt: rawEvent.receivedAt)],
                didReleasePhysicalKey: wasPressed
            )
        case .keyUp, .flagsChanged, .tapDisabledByTimeout, .tapDisabledByUserInput:
            return nil
        }
    }

    private mutating func handleRewriteIfApplicable(
        _ rawEvent: HotkeyRawEvent,
        maskedModifiers: HotkeyModifiers
    ) -> HotkeyStateMachineOutput? {
        if let rewriteKey = swallowingRewriteKeyCode, rawEvent.keyCode == rewriteKey {
            switch rawEvent.kind {
            case .keyUp:
                isRewriteKeyHeld = false
                swallowingRewriteKeyCode = nil
                swallowingRewriteKeyUpDeadline = nil
                return HotkeyStateMachineOutput(shouldSwallow: true)
            case .keyDown:
                if rawEvent.isAutorepeat || isRewriteKeyHeld {
                    return HotkeyStateMachineOutput(shouldSwallow: true)
                }
                swallowingRewriteKeyCode = nil
                swallowingRewriteKeyUpDeadline = nil
            case .flagsChanged, .tapDisabledByTimeout, .tapDisabledByUserInput:
                break
            }
        }

        guard let rewrite = rewriteBinding,
              rewrite != trigger.binding else {
            return nil
        }

        switch rawEvent.kind {
        case .keyDown:
            guard HotkeyValidation.matches(binding: rewrite, keyCode: rawEvent.keyCode, modifiers: maskedModifiers) else {
                return nil
            }
            if rawEvent.isAutorepeat || isRewriteKeyHeld {
                return HotkeyStateMachineOutput(shouldSwallow: true)
            }
            isRewriteKeyHeld = true
            swallowingRewriteKeyCode = rewrite.keyCode
            swallowingRewriteKeyUpDeadline = nil
            return HotkeyStateMachineOutput(shouldSwallow: true, didTriggerRewrite: true)

        case .keyUp:
            guard isRewriteKeyHeld, rawEvent.keyCode == rewrite.keyCode else {
                return nil
            }
            isRewriteKeyHeld = false
            swallowingRewriteKeyCode = nil
            swallowingRewriteKeyUpDeadline = nil
            return HotkeyStateMachineOutput(shouldSwallow: true)

        case .flagsChanged:
            guard isRewriteKeyHeld, !maskedModifiers.contains(rewrite.normalizedModifiers) else {
                return nil
            }
            isRewriteKeyHeld = false
            swallowingRewriteKeyCode = rewrite.keyCode
            swallowingRewriteKeyUpDeadline = rawEvent.receivedAt + Self.earlyModifierSwallowWindow
            return nil

        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            return nil
        }
    }

    private mutating func handlePostEarlyReleaseSwallow(
        _ rawEvent: HotkeyRawEvent,
        maskedModifiers: HotkeyModifiers
    ) -> HotkeyStateMachineOutput? {
        guard let swallowedKeyCode = swallowingReleasedKeyCode,
              rawEvent.keyCode == swallowedKeyCode else {
            return nil
        }

        switch rawEvent.kind {
        case .keyDown:
            if rawEvent.isAutorepeat {
                return HotkeyStateMachineOutput(shouldSwallow: true)
            }
            // A fresh physical key-down means any previous key-up was already missed; clear stale window.
            swallowingReleasedKeyCode = nil
            swallowingKeyUpDeadline = nil
            return nil
        case .keyUp:
            swallowingReleasedKeyCode = nil
            swallowingKeyUpDeadline = nil
            return HotkeyStateMachineOutput(shouldSwallow: true)
        case .flagsChanged, .tapDisabledByTimeout, .tapDisabledByUserInput:
            return nil
        }
    }

    private mutating func processKeyCombo(
        _ rawEvent: HotkeyRawEvent,
        targetKeyCode: UInt16,
        requiredModifiers: HotkeyModifiers,
        maskedModifiers: HotkeyModifiers
    ) -> HotkeyStateMachineOutput {
        switch rawEvent.kind {
        case .keyDown:
            guard rawEvent.keyCode == targetKeyCode else {
                return HotkeyStateMachineOutput(shouldSwallow: false)
            }
            if isPressed {
                // Swallow autorepeats (and duplicate keyDown) while the combo key is held.
                return HotkeyStateMachineOutput(shouldSwallow: true)
            }
            guard !rawEvent.isAutorepeat, maskedModifiers == requiredModifiers else {
                return HotkeyStateMachineOutput(shouldSwallow: false)
            }
            isPressed = true
            activeComboKeyCode = targetKeyCode
            return HotkeyStateMachineOutput(
                shouldSwallow: true,
                events: [.pressed(trigger: trigger, receivedAt: rawEvent.receivedAt)]
            )

        case .keyUp:
            guard isPressed, rawEvent.keyCode == targetKeyCode else {
                return HotkeyStateMachineOutput(shouldSwallow: false)
            }
            isPressed = false
            activeComboKeyCode = nil
            swallowingReleasedKeyCode = nil
            swallowingKeyUpDeadline = nil
            switch triggerMode {
            case .toggle:
                return HotkeyStateMachineOutput(
                    shouldSwallow: true,
                    didReleasePhysicalKey: true
                )
            case .hold:
                return HotkeyStateMachineOutput(
                    shouldSwallow: true,
                    events: [.released(trigger: trigger, reason: .normal, receivedAt: rawEvent.receivedAt)]
                )
            }

        case .flagsChanged:
            guard isPressed, !maskedModifiers.contains(requiredModifiers) else {
                return HotkeyStateMachineOutput(shouldSwallow: false)
            }
            // Modifier lifted before main key: swallow lingering main keyUp/repeats in both modes;
            // only emit `.released` in `.hold` mode.
            isPressed = false
            swallowingReleasedKeyCode = activeComboKeyCode ?? targetKeyCode
            swallowingKeyUpDeadline = rawEvent.receivedAt + Self.earlyModifierSwallowWindow
            activeComboKeyCode = nil
            switch triggerMode {
            case .toggle:
                return HotkeyStateMachineOutput(
                    shouldSwallow: false,
                    didReleasePhysicalKey: true
                )
            case .hold:
                return HotkeyStateMachineOutput(
                    shouldSwallow: false,
                    events: [.released(trigger: trigger, reason: .modifierReleased, receivedAt: rawEvent.receivedAt)]
                )
            }

        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            return HotkeyStateMachineOutput(shouldSwallow: false)
        }
    }

    private mutating func processModifierOnly(
        _ rawEvent: HotkeyRawEvent,
        targetKeyCode: UInt16,
        requiredModifier: HotkeyModifiers,
        maskedModifiers: HotkeyModifiers
    ) -> HotkeyStateMachineOutput {
        guard rawEvent.kind == .flagsChanged else {
            return HotkeyStateMachineOutput(shouldSwallow: false)
        }

        if !isPressed {
            guard rawEvent.keyCode == targetKeyCode, maskedModifiers == requiredModifier else {
                return HotkeyStateMachineOutput(shouldSwallow: false)
            }
            isPressed = true
            return HotkeyStateMachineOutput(
                shouldSwallow: false,
                events: [.pressed(trigger: trigger, receivedAt: rawEvent.receivedAt)]
            )
        } else {
            guard rawEvent.keyCode == targetKeyCode || !maskedModifiers.contains(requiredModifier) else {
                return HotkeyStateMachineOutput(shouldSwallow: false)
            }
            isPressed = false
            switch triggerMode {
            case .toggle:
                return HotkeyStateMachineOutput(
                    shouldSwallow: false,
                    didReleasePhysicalKey: true
                )
            case .hold:
                return HotkeyStateMachineOutput(
                    shouldSwallow: false,
                    events: [.released(trigger: trigger, reason: .normal, receivedAt: rawEvent.receivedAt)]
                )
            }
        }
    }
}

/// Signals emitted by an event tap backend to `@MainActor` `HotkeyService`.
enum HotkeyTapSignal: Sendable {
    case event(HotkeyEvent)
    case physicalReleased
    case rewriteTriggered
    case manualKeyboardEdit
    case checkHealth
    case disabledByUserInput
}

/// Snapshot of physical HID state and Secure Input queried on `@MainActor` by the watchdog.
struct HotkeySystemInputSnapshot: Equatable, Sendable {
    let isSecureInputEnabled: Bool
    let activeModifiers: HotkeyModifiers
    let isTriggerKeyDown: Bool

    @MainActor
    static func live(for trigger: HotkeyTrigger) -> HotkeySystemInputSnapshot {
        let secureInput = IsSecureEventInputEnabled()
        let flags = HotkeyModifiers(
            rawValue: CGEventSource.flagsState(.combinedSessionState).rawValue
        ).intersection(.relevantMask)
        let keyDown: Bool
        switch trigger {
        case let .keyCombo(keyCode, _):
            keyDown = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode))
        case let .modifierOnly(keyCode, _):
            keyDown = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode))
        }
        return HotkeySystemInputSnapshot(
            isSecureInputEnabled: secureInput,
            activeModifiers: flags,
            isTriggerKeyDown: keyDown
        )
    }
}

/// Internal backend abstraction enabling deterministic unit testing of `HotkeyService`.
protocol HotkeyTapBackend: AnyObject, Sendable {
    var mode: HotkeyTapMode { get }
    var isTapEnabled: Bool { get }
    func updateTrigger(_ trigger: HotkeyTrigger) -> HotkeyEvent?
    func updateRewriteBinding(_ binding: HotkeyBinding?)
    func updateTriggerMode(_ triggerMode: HotkeyTriggerMode) -> HotkeyEvent?
    func updateDictationActive(_ isActive: Bool)
    func updateActiveTargetPID(_ pid: pid_t?)
    func updateShouldCaptureEscape(_ predicate: (@Sendable () -> Bool)?)
    func updateBlockReturnWhileLiveTyping(_ enabled: Bool)
    func forceRelease(reason: HotkeyReleaseReason) -> HotkeyEvent?
    func stop()
}

extension HotkeyTapBackend {
    func updateRewriteBinding(_ binding: HotkeyBinding?) {}
    func updateActiveTargetPID(_ pid: pid_t?) {}
    func updateShouldCaptureEscape(_ predicate: (@Sendable () -> Bool)?) {}
    func updateBlockReturnWhileLiveTyping(_ enabled: Bool) {}
}

/// Thread-safe `CGEventTap` backend running on a dedicated `.userInteractive` `CFRunLoop` thread.
private final class CGEventTapBackend: HotkeyTapBackend, @unchecked Sendable {
    struct LockedState: Sendable {
        var machine: HotkeyStateMachine
        var activeTargetPID: pid_t? = nil
        var shouldCaptureEscape: (@Sendable () -> Bool)? = nil
        var blockReturnWhileLiveTyping: Bool = false
        var swallowedReturnKeyCodes: Set<UInt16> = []
        var isStopping: Bool = false
    }

    let mode: HotkeyTapMode
    private let stateLock: OSAllocatedUnfairLock<LockedState>
    private let handleLock = NSLock()
    private let signalContinuation: AsyncStream<HotkeyTapSignal>.Continuation

    private var tapPort: CFMachPort?
    private var runLoop: CFRunLoop?
    private var tapThread: Thread?

    private init(
        mode: HotkeyTapMode,
        trigger: HotkeyTrigger,
        triggerMode: HotkeyTriggerMode,
        rewriteBinding: HotkeyBinding?,
        isDictationActive: Bool,
        activeTargetPID: pid_t?,
        shouldCaptureEscape: (@Sendable () -> Bool)?,
        blockReturnWhileLiveTyping: Bool,
        signalContinuation: AsyncStream<HotkeyTapSignal>.Continuation
    ) {
        self.mode = mode
        self.stateLock = OSAllocatedUnfairLock(
            initialState: LockedState(
                machine: HotkeyStateMachine(
                    trigger: trigger,
                    triggerMode: triggerMode,
                    rewriteBinding: rewriteBinding,
                    isDictationActive: isDictationActive
                ),
                activeTargetPID: activeTargetPID,
                shouldCaptureEscape: shouldCaptureEscape,
                blockReturnWhileLiveTyping: blockReturnWhileLiveTyping
            )
        )
        self.signalContinuation = signalContinuation
    }

    var isTapEnabled: Bool {
        handleLock.withLock {
            guard let tapPort else { return false }
            return CGEvent.tapIsEnabled(tap: tapPort)
        }
    }

    static func start(
        mode: HotkeyTapMode,
        trigger: HotkeyTrigger,
        triggerMode: HotkeyTriggerMode = .toggle,
        rewriteBinding: HotkeyBinding? = nil,
        isDictationActive: Bool,
        activeTargetPID: pid_t? = nil,
        shouldCaptureEscape: (@Sendable () -> Bool)? = nil,
        blockReturnWhileLiveTyping: Bool = false,
        signalContinuation: AsyncStream<HotkeyTapSignal>.Continuation
    ) -> CGEventTapBackend? {
        let backend = CGEventTapBackend(
            mode: mode,
            trigger: trigger,
            triggerMode: triggerMode,
            rewriteBinding: rewriteBinding,
            isDictationActive: isDictationActive,
            activeTargetPID: activeTargetPID,
            shouldCaptureEscape: shouldCaptureEscape,
            blockReturnWhileLiveTyping: blockReturnWhileLiveTyping,
            signalContinuation: signalContinuation
        )
        return backend.launchRunLoopThread() ? backend : nil
    }

    func updateTrigger(_ trigger: HotkeyTrigger) -> HotkeyEvent? {
        let now = ContinuousClock.now
        return stateLock.withLock { state in
            state.machine.updateTrigger(trigger, at: now)
        }
    }

    func updateRewriteBinding(_ binding: HotkeyBinding?) {
        stateLock.withLock { state in
            state.machine.updateRewriteBinding(binding)
        }
    }

    func updateTriggerMode(_ triggerMode: HotkeyTriggerMode) -> HotkeyEvent? {
        let now = ContinuousClock.now
        return stateLock.withLock { state in
            state.machine.updateTriggerMode(triggerMode, at: now)
        }
    }

    func updateDictationActive(_ isActive: Bool) {
        stateLock.withLock { state in
            state.machine.isDictationActive = isActive
        }
    }

    func updateActiveTargetPID(_ pid: pid_t?) {
        stateLock.withLock { state in
            state.activeTargetPID = pid
        }
    }

    func updateShouldCaptureEscape(_ predicate: (@Sendable () -> Bool)?) {
        stateLock.withLock { state in
            state.shouldCaptureEscape = predicate
        }
    }

    func updateBlockReturnWhileLiveTyping(_ enabled: Bool) {
        stateLock.withLock { state in
            state.blockReturnWhileLiveTyping = enabled
        }
    }

    func forceRelease(reason: HotkeyReleaseReason) -> HotkeyEvent? {
        let now = ContinuousClock.now
        return stateLock.withLock { state in
            state.machine.forceRelease(reason: reason, at: now)
        }
    }

    private struct TapHandles: @unchecked Sendable {
        var port: CFMachPort?
        var loop: CFRunLoop?
    }

    func stop() {
        let handles = stateLock.withLock { state -> TapHandles in
            state.isStopping = true
            state.swallowedReturnKeyCodes.removeAll()
            return handleLock.withLock {
                let current = TapHandles(port: tapPort, loop: runLoop)
                tapPort = nil
                runLoop = nil
                return current
            }
        }
        if let port = handles.port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop = handles.loop {
            CFRunLoopStop(loop)
        }
    }

    private func launchRunLoopThread() -> Bool {
        let startupSemaphore = DispatchSemaphore(value: 0)
        let startupBox = OSAllocatedUnfairLock(initialState: false)
        let retainedPointer = Unmanaged.passRetained(self)

        let thread = Thread { [weak self] in
            defer {
                retainedPointer.release()
            }
            guard let self else {
                startupSemaphore.signal()
                return
            }

            let eventMask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
                | (1 << CGEventType.keyUp.rawValue)
                | (1 << CGEventType.flagsChanged.rawValue)

            let options: CGEventTapOptions = switch self.mode {
            case .activeFilter:
                .defaultTap
            case .listenOnly:
                .listenOnly
            }

            guard let port = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: options,
                eventsOfInterest: eventMask,
                callback: Self.eventTapCallback,
                userInfo: retainedPointer.toOpaque()
            ),
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
                startupBox.withLock { $0 = false }
                startupSemaphore.signal()
                return
            }

            let currentRunLoop = CFRunLoopGetCurrent()
            let pendingHandles = TapHandles(port: port, loop: currentRunLoop)
            let stoppedEarly = self.stateLock.withLock { state -> Bool in
                if state.isStopping {
                    return true
                }
                self.handleLock.withLock {
                    self.tapPort = pendingHandles.port
                    self.runLoop = pendingHandles.loop
                }
                return false
            }
            if stoppedEarly {
                CFMachPortInvalidate(port)
                startupBox.withLock { $0 = false }
                startupSemaphore.signal()
                return
            }

            CFRunLoopAddSource(currentRunLoop, source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)

            startupBox.withLock { $0 = true }
            startupSemaphore.signal()

            CFRunLoopRun()

            CFRunLoopRemoveSource(currentRunLoop, source, .commonModes)
            CFMachPortInvalidate(port)
            self.handleLock.withLock {
                self.tapPort = nil
                self.runLoop = nil
            }
        }

        thread.name = "com.hyder.Hush.HotkeyTap"
        thread.qualityOfService = .userInteractive
        self.tapThread = thread
        thread.start()

        startupSemaphore.wait()
        return startupBox.withLock { $0 }
    }

    private func handleCGEvent(
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        let now = ContinuousClock.now
        guard let rawEvent = Self.makeRawEvent(type: type, event: event, receivedAt: now) else {
            return Unmanaged.passUnretained(event)
        }

        let probePlan = stateLock.withLock { state -> (
            isStopping: Bool,
            swallowReturnKeyUp: Bool,
            checkReturnKeyDown: Bool,
            checkEscape: Bool,
            checkManualEdit: Bool,
            targetPID: pid_t?,
            customEscapeCheck: (@Sendable () -> Bool)?
        ) in
            if state.isStopping {
                return (true, false, false, false, false, nil, nil)
            }
            let isReturnKey = rawEvent.keyCode == UInt16(kVK_Return) || rawEvent.keyCode == UInt16(kVK_ANSI_KeypadEnter)
            if isReturnKey && rawEvent.userData != HotkeyStateMachine.syntheticEventUserData {
                if rawEvent.kind == .keyUp, state.swallowedReturnKeyCodes.remove(rawEvent.keyCode) != nil {
                    return (false, true, false, false, false, nil, nil)
                }
                if mode == .activeFilter,
                   state.blockReturnWhileLiveTyping,
                   state.machine.isDictationActive,
                   rawEvent.kind == .keyDown,
                   rawEvent.modifiers.intersection(.relevantMask).isEmpty {
                    return (false, false, true, false, false, state.activeTargetPID, nil)
                }
            }
            guard state.machine.isDictationActive,
                  rawEvent.userData != HotkeyStateMachine.syntheticEventUserData,
                  rawEvent.kind == .keyDown else {
                return (false, false, false, false, false, nil, nil)
            }
            let masked = rawEvent.modifiers.intersection(.relevantMask)
            let isEscape = HotkeyValidation.isEscapeKey(keyCode: rawEvent.keyCode)
            let isCandidateEdit = !isEscape
                && HotkeyStateMachine.isManualEditKey(keyCode: rawEvent.keyCode, modifiers: masked)
                && !state.machine.matchesPrimaryOrRewrite(keyCode: rawEvent.keyCode, modifiers: masked)
            return (
                false,
                false,
                false,
                isEscape,
                isCandidateEdit,
                state.activeTargetPID,
                state.shouldCaptureEscape
            )
        }

        if probePlan.swallowReturnKeyUp {
            return nil
        }

        guard !probePlan.isStopping else {
            return Unmanaged.passUnretained(event)
        }

        // Evaluate window/frontmost checks outside stateLock to avoid holding the lock during WindowServer calls.
        if probePlan.checkReturnKeyDown {
            let allowReturnSwallow = HotkeyService.shouldSwallowLiveTypingReturn(
                mode: mode,
                blockReturnWhileLiveTyping: true,
                isDictationActive: true,
                modifiers: rawEvent.modifiers,
                targetPID: probePlan.targetPID
            )
            if allowReturnSwallow {
                let swallowed = stateLock.withLock { state -> Bool in
                    guard !state.isStopping,
                          state.blockReturnWhileLiveTyping,
                          state.machine.isDictationActive else {
                        return false
                    }
                    state.swallowedReturnKeyCodes.insert(rawEvent.keyCode)
                    return true
                }
                if swallowed {
                    return nil
                }
            }
        }

        let allowEscapeCapture: Bool? = probePlan.checkEscape
            ? (probePlan.customEscapeCheck?()
                ?? HotkeyService.defaultShouldCaptureEscape(targetPID: probePlan.targetPID))
            : nil

        let allowManualEditDetection: Bool? = probePlan.checkManualEdit
            ? HotkeyService.defaultShouldDetectManualEdit(targetPID: probePlan.targetPID)
            : nil

        let (output, isStopping) = stateLock.withLock { state -> (HotkeyStateMachineOutput, Bool) in
            if state.isStopping {
                return (HotkeyStateMachineOutput(shouldSwallow: false), true)
            }
            return (
                state.machine.process(
                    rawEvent,
                    allowEscapeCapture: allowEscapeCapture,
                    allowManualEditDetection: allowManualEditDetection
                ),
                false
            )
        }

        guard !isStopping else {
            return Unmanaged.passUnretained(event)
        }

        if output.shouldReenableTap {
            let port = handleLock.withLock { tapPort }
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
        }

        for emitted in output.events {
            signalContinuation.yield(.event(emitted))
        }
        if output.didReleasePhysicalKey {
            signalContinuation.yield(.physicalReleased)
        }
        if output.didTriggerRewrite {
            signalContinuation.yield(.rewriteTriggered)
        }
        if output.didDetectManualEdit {
            signalContinuation.yield(.manualKeyboardEdit)
        }
        if output.shouldRunRecoveryCheck {
            signalContinuation.yield(.checkHealth)
        }
        if output.tapDisabledByUser {
            signalContinuation.yield(.disabledByUserInput)
        }

        if output.shouldSwallow && mode == .activeFilter {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private static func makeRawEvent(
        type: CGEventType,
        event: CGEvent,
        receivedAt: ContinuousClock.Instant
    ) -> HotkeyRawEvent? {
        let kind: HotkeyRawEvent.Kind
        switch type {
        case .keyDown:
            kind = .keyDown
        case .keyUp:
            kind = .keyUp
        case .flagsChanged:
            kind = .flagsChanged
        case .tapDisabledByTimeout:
            return HotkeyRawEvent(kind: .tapDisabledByTimeout, receivedAt: receivedAt)
        case .tapDisabledByUserInput:
            return HotkeyRawEvent(kind: .tapDisabledByUserInput, receivedAt: receivedAt)
        default:
            return nil
        }

        let keyCodeValue = event.getIntegerValueField(.keyboardEventKeycode)
        let keyCode = UInt16(clamping: max(0, keyCodeValue))
        let modifiers = HotkeyModifiers(rawValue: event.flags.rawValue).intersection(.relevantMask)
        let isAutorepeat = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let userData = event.getIntegerValueField(.eventSourceUserData)

        return HotkeyRawEvent(
            kind: kind,
            keyCode: keyCode,
            modifiers: modifiers,
            isAutorepeat: isAutorepeat,
            userData: userData,
            receivedAt: receivedAt
        )
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let backend = Unmanaged<CGEventTapBackend>.fromOpaque(userInfo).takeUnretainedValue()
        return backend.handleCGEvent(type: type, event: event)
    }
}

private final class UncheckedEventMonitorBox: @unchecked Sendable {
    let monitor: Any

    init(_ monitor: Any) {
        self.monitor = monitor
    }
}

private final class LocalEventMonitorHolder: @unchecked Sendable {
    private var monitorBox: UncheckedEventMonitorBox?

    init(_ monitor: Any?) {
        if let monitor {
            self.monitorBox = UncheckedEventMonitorBox(monitor)
        }
    }

    func invalidate() {
        guard let box = monitorBox else { return }
        monitorBox = nil
        if Thread.isMainThread {
            NSEvent.removeMonitor(box.monitor)
        } else {
            DispatchQueue.main.async {
                NSEvent.removeMonitor(box.monitor)
            }
        }
    }
}

/// Manages global push-to-talk / click-to-speak hotkey detection, permission-safe `CGEventTap`
/// lifecycle, sleep/wake recovery, active-hold watchdog checks, and local `Esc` fallback.
@MainActor
@Observable
final class HotkeyService: HotkeyControlling {
    static let primaryBindingDefaultsKey = "hush.hotkey.primaryBinding"
    static let rewriteBindingDefaultsKey = "hush.hotkey.rewriteBinding"
    private static let escapeDeduplicationWindow: Duration = .milliseconds(50)

    nonisolated private static let launcherOverlayOwnerNames: Set<String> = [
        "Spotlight",
        "Raycast",
        "Alfred",
        "CoreServicesUIAgent"
    ]

    /// Returns `true` when an on-screen launcher or system overlay window (Spotlight, Raycast,
    /// Alfred, CoreServicesUIAgent) is currently visible and should receive keyboard input directly.
    nonisolated static func isLauncherOverlayVisible() -> Bool {
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        for info in windowList {
            guard let ownerName = info[kCGWindowOwnerName as String] as? String,
                  launcherOverlayOwnerNames.contains(ownerName) else {
                continue
            }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            if let isOnscreen = info[kCGWindowIsOnscreen as String] as? Bool, !isOnscreen {
                continue
            }
            guard let layer = info[kCGWindowLayer as String] as? Int, layer >= 0 else {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            if bounds.width > 80 && bounds.height > 30 {
                return true
            }
        }
        return false
    }

    /// Default check determining whether `Esc` should cancel active dictation or pass through
    /// to Spotlight, Raycast, Alfred, CoreServicesUIAgent, or another foreground application.
    nonisolated static func defaultShouldCaptureEscape(targetPID: pid_t?) -> Bool {
        if isLauncherOverlayVisible() {
            return false
        }
        if let targetPID,
           let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            let selfPID = ProcessInfo.processInfo.processIdentifier
            if frontmostPID != targetPID && frontmostPID != selfPID {
                return false
            }
        }
        return true
    }

    /// Pure gating check deciding whether an unmodified `Return` / `Keypad Enter` should be
    /// swallowed during active live-typing dictation for the targeted foreground application.
    nonisolated static func shouldSwallowLiveTypingReturn(
        mode: HotkeyTapMode,
        blockReturnWhileLiveTyping: Bool,
        isDictationActive: Bool,
        modifiers: HotkeyModifiers,
        targetPID: pid_t?,
        frontmostPID: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier,
        launcherOverlayVisible: Bool = isLauncherOverlayVisible()
    ) -> Bool {
        guard mode == .activeFilter,
              blockReturnWhileLiveTyping,
              isDictationActive,
              modifiers.intersection(.relevantMask).isEmpty,
              !launcherOverlayVisible else {
            return false
        }
        guard let targetPID else {
            return true
        }
        return frontmostPID == targetPID
    }

    /// Default check determining whether manual keyboard edits during dictation belong to the target app.
    nonisolated static func defaultShouldDetectManualEdit(targetPID: pid_t?) -> Bool {
        if isLauncherOverlayVisible() {
            return false
        }
        guard let targetPID else {
            return true
        }
        guard let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return false
        }
        return frontmostPID == targetPID
    }

    typealias BackendFactory = @MainActor (
        _ mode: HotkeyTapMode,
        _ trigger: HotkeyTrigger,
        _ triggerMode: HotkeyTriggerMode,
        _ isDictationActive: Bool,
        _ signalContinuation: AsyncStream<HotkeyTapSignal>.Continuation
    ) -> (any HotkeyTapBackend)?

    typealias SystemInputProbe = @MainActor (_ trigger: HotkeyTrigger) -> HotkeySystemInputSnapshot

    private(set) var state: HotkeyServiceState = .stopped

    var trigger: HotkeyTrigger {
        didSet {
            guard trigger != oldValue else { return }
            if let releaseEvent = backend?.updateTrigger(trigger) {
                emit(releaseEvent)
            }
            if case let .active(mode, true) = state {
                stopWatchdog()
                state = .active(mode: mode, isPressed: false)
            }
        }
    }

    /// The current customizable key-combo binding for dictation, or `nil` when using a modifier-only trigger.
    var binding: HotkeyBinding? {
        trigger.binding
    }

    /// Optional global shortcut dedicated to Quick Rewrite.
    private(set) var rewriteBinding: HotkeyBinding?

    /// Invoked on `@MainActor` when the optional Quick Rewrite global shortcut is pressed.
    @ObservationIgnored
    var onRewriteShortcut: (@MainActor () -> Void)?

    var triggerMode: HotkeyTriggerMode {
        didSet {
            guard triggerMode != oldValue else { return }
            if triggerMode == .toggle {
                stopWatchdog()
            }
            if let releaseEvent = backend?.updateTriggerMode(triggerMode) {
                emit(releaseEvent)
            }
            if case let .active(mode, true) = state, oldValue == .hold {
                state = .active(mode: mode, isPressed: false)
            }
        }
    }

    var isDictationActive: Bool = false {
        didSet {
            backend?.updateDictationActive(isDictationActive)
        }
    }

    /// When `true` (active live-typing dictation), swallows physical `Return` / `Keypad Enter`
    /// so the user cannot accidentally send a message before live typing finishes cleaning up.
    @ObservationIgnored
    var blockReturnWhileLiveTyping: Bool = false {
        didSet {
            backend?.updateBlockReturnWhileLiveTyping(blockReturnWhileLiveTyping)
        }
    }

    /// Process identifier of the app that owns the active dictation target field, if known.
    @ObservationIgnored
    var activeTargetPID: pid_t? = nil {
        didSet {
            backend?.updateActiveTargetPID(activeTargetPID)
        }
    }

    /// Optional override deciding whether `Esc` cancels dictation (`true`) or passes through (`false`).
    /// When `nil`, `HotkeyService.defaultShouldCaptureEscape(targetPID:)` is used.
    @ObservationIgnored
    var shouldCaptureEscape: (@Sendable () -> Bool)? = nil {
        didSet {
            backend?.updateShouldCaptureEscape(shouldCaptureEscape)
        }
    }

    /// Invoked on `@MainActor` (coalesced, non-blocking) when the user manually types, navigates,
    /// or edits text in the target app during active dictation.
    @ObservationIgnored
    var onManualKeyboardEdit: (@MainActor () -> Void)?

    let events: AsyncStream<HotkeyEvent>

    @ObservationIgnored
    private let eventContinuation: AsyncStream<HotkeyEvent>.Continuation
    @ObservationIgnored
    private let permissionsService: any PermissionProviding
    @ObservationIgnored
    private let backendFactory: BackendFactory
    @ObservationIgnored
    private let systemInputProbe: SystemInputProbe
    @ObservationIgnored
    private let watchdogInterval: Duration
    @ObservationIgnored
    private let userDefaults: UserDefaults?
    @ObservationIgnored
    private var allowListenOnlyFallback: Bool = false

    @ObservationIgnored
    private let usesLiveCGEventTap: Bool
    @ObservationIgnored
    private var backend: (any HotkeyTapBackend)?
    @ObservationIgnored
    private var signalTask: Task<Void, Never>?
    @ObservationIgnored
    private var watchdogTask: Task<Void, Never>?
    @ObservationIgnored
    private var observerTasks: [Task<Void, Never>] = []
    @ObservationIgnored
    private var localEscapeMonitorHolder: LocalEventMonitorHolder?
    @ObservationIgnored
    private var lastEscapeEmissionTime: ContinuousClock.Instant?
    @ObservationIgnored
    private var pendingManualEditTask: Task<Void, Never>?

    convenience init(
        permissionsService: (any PermissionProviding)? = nil,
        trigger: HotkeyTrigger = .optionSpace,
        triggerMode: HotkeyTriggerMode = .toggle,
        rewriteBinding: HotkeyBinding? = nil,
        userDefaults: UserDefaults? = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? .standard : nil,
        observeSystemNotifications: Bool = true
    ) {
        let resolvedTrigger: HotkeyTrigger
        if trigger == .optionSpace,
           let userDefaults,
           let savedPrimary = Self.loadPrimaryBinding(from: userDefaults),
           case .success = HotkeyValidation.validate(savedPrimary, role: .primary) {
            resolvedTrigger = savedPrimary.trigger
        } else {
            resolvedTrigger = trigger
        }

        let resolvedRewrite: HotkeyBinding?
        if let rewriteBinding {
            resolvedRewrite = rewriteBinding
        } else if let userDefaults,
                  let savedRewrite = Self.loadRewriteBinding(from: userDefaults),
                  case .success = HotkeyValidation.validate(savedRewrite, role: .rewrite, conflictingWith: resolvedTrigger.binding) {
            resolvedRewrite = savedRewrite
        } else {
            resolvedRewrite = nil
        }

        self.init(
            permissionsService: permissionsService,
            trigger: resolvedTrigger,
            triggerMode: triggerMode,
            rewriteBinding: resolvedRewrite,
            userDefaults: userDefaults,
            observeSystemNotifications: observeSystemNotifications,
            watchdogInterval: .milliseconds(150),
            systemInputProbe: { HotkeySystemInputSnapshot.live(for: $0) },
            usesLiveCGEventTap: true,
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                CGEventTapBackend.start(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    rewriteBinding: nil,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
            }
        )
    }

    init(
        permissionsService: (any PermissionProviding)? = nil,
        trigger: HotkeyTrigger = .optionSpace,
        triggerMode: HotkeyTriggerMode = .toggle,
        rewriteBinding: HotkeyBinding? = nil,
        userDefaults: UserDefaults? = nil,
        observeSystemNotifications: Bool = true,
        watchdogInterval: Duration = .milliseconds(150),
        systemInputProbe: @escaping SystemInputProbe,
        usesLiveCGEventTap: Bool = false,
        backendFactory: @escaping BackendFactory
    ) {
        self.permissionsService = permissionsService ?? PermissionsService()
        self.trigger = trigger
        self.triggerMode = triggerMode
        self.rewriteBinding = rewriteBinding
        self.userDefaults = userDefaults
        self.watchdogInterval = watchdogInterval
        self.systemInputProbe = systemInputProbe
        self.backendFactory = backendFactory
        self.usesLiveCGEventTap = usesLiveCGEventTap

        var capturedContinuation: AsyncStream<HotkeyEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.eventContinuation = capturedContinuation!

        if observeSystemNotifications {
            startObservingSystemLifecycle()
            installLocalEscapeMonitor()
        }
    }

    static func loadPrimaryBinding(from userDefaults: UserDefaults) -> HotkeyBinding? {
        guard let data = userDefaults.data(forKey: primaryBindingDefaultsKey) else { return nil }
        return try? JSONDecoder().decode(HotkeyBinding.self, from: data)
    }

    static func loadRewriteBinding(from userDefaults: UserDefaults) -> HotkeyBinding? {
        guard let data = userDefaults.data(forKey: rewriteBindingDefaultsKey) else { return nil }
        return try? JSONDecoder().decode(HotkeyBinding.self, from: data)
    }

    /// Validates, applies immediately to the live event tap, and persists the primary dictation shortcut.
    @discardableResult
    func updateBinding(_ newBinding: HotkeyBinding) -> Result<HotkeyBinding, HotkeyValidationError> {
        let result = HotkeyValidation.validate(newBinding, role: .primary, conflictingWith: rewriteBinding)
        guard case let .success(validated) = result else {
            return result
        }
        trigger = validated.trigger
        if let userDefaults, let encoded = try? JSONEncoder().encode(validated) {
            userDefaults.set(encoded, forKey: Self.primaryBindingDefaultsKey)
        }
        return .success(validated)
    }

    /// Validates, applies immediately to the live event tap, and persists the optional Quick Rewrite shortcut.
    @discardableResult
    func updateRewriteBinding(_ newBinding: HotkeyBinding?) -> Result<HotkeyBinding?, HotkeyValidationError> {
        guard let newBinding else {
            rewriteBinding = nil
            backend?.updateRewriteBinding(nil)
            userDefaults?.removeObject(forKey: Self.rewriteBindingDefaultsKey)
            return .success(nil)
        }
        let result = HotkeyValidation.validate(newBinding, role: .rewrite, conflictingWith: trigger.binding)
        guard case let .success(validated) = result else {
            return result.map { Optional($0) }
        }
        rewriteBinding = validated
        backend?.updateRewriteBinding(validated)
        if let userDefaults, let encoded = try? JSONEncoder().encode(validated) {
            userDefaults.set(encoded, forKey: Self.rewriteBindingDefaultsKey)
        }
        return .success(validated)
    }

    func clearRewriteBinding() {
        _ = updateRewriteBinding(nil)
    }

    func resetBindingToDefault() {
        _ = updateBinding(.defaultPrimary)
    }

    deinit {
        for task in observerTasks {
            task.cancel()
        }
        watchdogTask?.cancel()
        signalTask?.cancel()
        pendingManualEditTask?.cancel()
        backend?.stop()
        localEscapeMonitorHolder?.invalidate()
        eventContinuation.finish()
    }

    /// Starts the global event tap only after preflighting TCC permissions so macOS
    /// never presents an unexpected permission prompt at launch.
    func startIfAuthorized(allowListenOnlyFallback: Bool = false) {
        self.allowListenOnlyFallback = allowListenOnlyFallback
        configureTapFromCurrentPermissions()
    }

    /// Refreshes TCC statuses and creates, upgrades, or tears down the event tap as needed.
    func refreshPermissionsAndTap() {
        configureTapFromCurrentPermissions()
    }

    /// Synchronously tears down the active event tap and releases any held push-to-talk state.
    func stopAndCleanUp() {
        stopWatchdog()
        pendingManualEditTask?.cancel()
        pendingManualEditTask = nil
        releaseActiveHoldIfNeeded(reason: .tapReconfigured)
        tearDownBackend()
        state = .stopped
    }

    private func configureTapFromCurrentPermissions() {
        permissionsService.refreshAllStatuses()

        let hasAX = permissionsService.isAccessibilityTrusted
        let hasInputMonitoring = permissionsService.hasInputMonitoringAccess

        let desiredMode: HotkeyTapMode?
        if hasAX {
            desiredMode = .activeFilter
        } else if allowListenOnlyFallback && hasInputMonitoring {
            desiredMode = .listenOnly
        } else {
            desiredMode = nil
        }

        guard let desiredMode else {
            stopWatchdog()
            releaseActiveHoldIfNeeded(reason: .tapReconfigured)
            tearDownBackend()
            state = .permissionRequired(accessibility: hasAX, inputMonitoring: hasInputMonitoring)
            return
        }

        if let existingBackend = backend,
           existingBackend.mode == desiredMode,
           existingBackend.isTapEnabled {
            if case .active = state {
                return
            }
            state = .active(mode: desiredMode, isPressed: false)
            return
        }

        stopWatchdog()
        releaseActiveHoldIfNeeded(reason: .tapReconfigured)
        tearDownBackend()

        var signalContinuation: AsyncStream<HotkeyTapSignal>.Continuation?
        let signalStream = AsyncStream<HotkeyTapSignal> { continuation in
            signalContinuation = continuation
        }
        guard let continuation = signalContinuation else {
            state = .failed("Failed to initialize event tap signal stream.")
            return
        }

        let createdBackend: (any HotkeyTapBackend)?
        if usesLiveCGEventTap {
            createdBackend = CGEventTapBackend.start(
                mode: desiredMode,
                trigger: trigger,
                triggerMode: triggerMode,
                rewriteBinding: rewriteBinding,
                isDictationActive: isDictationActive,
                activeTargetPID: activeTargetPID,
                shouldCaptureEscape: shouldCaptureEscape,
                blockReturnWhileLiveTyping: blockReturnWhileLiveTyping,
                signalContinuation: continuation
            )
        } else {
            createdBackend = backendFactory(desiredMode, trigger, triggerMode, isDictationActive, continuation)
        }

        guard let newBackend = createdBackend else {
            continuation.finish()
            state = .failed("Unable to create global keyboard event tap.")
            return
        }

        if !usesLiveCGEventTap {
            newBackend.updateRewriteBinding(rewriteBinding)
            newBackend.updateActiveTargetPID(activeTargetPID)
            newBackend.updateShouldCaptureEscape(shouldCaptureEscape)
            newBackend.updateBlockReturnWhileLiveTyping(blockReturnWhileLiveTyping)
        }
        backend = newBackend
        state = .active(mode: desiredMode, isPressed: false)

        signalTask = Task { [weak self] in
            for await signal in signalStream {
                guard !Task.isCancelled, let self else { break }
                self.handleTapSignal(signal)
            }
        }
    }

    private func tearDownBackend() {
        signalTask?.cancel()
        signalTask = nil
        backend?.stop()
        backend = nil
    }

    private func handleTapSignal(_ signal: HotkeyTapSignal) {
        switch signal {
        case let .event(hotkeyEvent):
            applyBackendEvent(hotkeyEvent)
        case .physicalReleased:
            if case let .active(mode, _) = state {
                state = .active(mode: mode, isPressed: false)
            }
        case .rewriteTriggered:
            onRewriteShortcut?()
        case .manualKeyboardEdit:
            notifyManualKeyboardEdit()
        case .checkHealth:
            if triggerMode == .hold {
                runHoldWatchdogCheck()
            }
        case .disabledByUserInput:
            refreshPermissionsAndTap()
        }
    }

    private func applyBackendEvent(_ hotkeyEvent: HotkeyEvent) {
        switch hotkeyEvent {
        case .pressed:
            if case let .active(mode, _) = state {
                state = .active(mode: mode, isPressed: true)
                if triggerMode == .hold {
                    startWatchdog()
                }
            }
            emit(hotkeyEvent)
        case .released:
            stopWatchdog()
            if case let .active(mode, _) = state {
                state = .active(mode: mode, isPressed: false)
            }
            emit(hotkeyEvent)
        case let .cancelledByEscape(receivedAt):
            emitEscapeIfNotDuplicate(at: receivedAt)
        }
    }

    /// Processes a local AppKit `Esc` key-down event when Hush is the active application.
    /// Returns `true` when the event should be swallowed.
    @discardableResult
    func processLocalEscapeKeyDown(
        keyCode: UInt16,
        modifiers: HotkeyModifiers,
        isAutorepeat: Bool,
        isAppActive: Bool,
        receivedAt: ContinuousClock.Instant = .now
    ) -> Bool {
        guard isDictationActive,
              isAppActive,
              HotkeyValidation.isEscapeKey(keyCode: keyCode),
              !modifiers.intersection(.relevantMask).contains([.command, .option]),
              modifiers.intersection(.relevantMask).subtracting(trigger.requiredModifiers).isEmpty else {
            return false
        }

        let canCapture = shouldCaptureEscape?() ?? Self.defaultShouldCaptureEscape(targetPID: activeTargetPID)
        guard canCapture else {
            return false
        }

        if isAutorepeat {
            return true
        }

        emitEscapeIfNotDuplicate(at: receivedAt)
        return true
    }

    private func notifyManualKeyboardEdit() {
        guard pendingManualEditTask == nil else { return }
        pendingManualEditTask = Task { @MainActor [weak self] in
            defer { self?.pendingManualEditTask = nil }
            guard let self, self.isDictationActive else { return }
            self.onManualKeyboardEdit?()
        }
    }

    private func emitEscapeIfNotDuplicate(at timestamp: ContinuousClock.Instant) {
        if let last = lastEscapeEmissionTime {
            let elapsed = last <= timestamp ? (timestamp - last) : (last - timestamp)
            if elapsed < Self.escapeDeduplicationWindow {
                return
            }
        }
        lastEscapeEmissionTime = timestamp
        stopWatchdog()
        if case let .active(mode, _) = state {
            state = .active(mode: mode, isPressed: false)
        }
        emit(.cancelledByEscape(receivedAt: timestamp))
    }

    private func releaseActiveHoldIfNeeded(
        reason: HotkeyReleaseReason,
        emitFallbackIfBackendAlreadyReleased: Bool = true
    ) {
        guard case let .active(mode, true) = state else { return }
        stopWatchdog()
        let releaseEvent: HotkeyEvent?
        if let backend {
            releaseEvent = backend.forceRelease(reason: reason)
                ?? ((triggerMode == .hold && emitFallbackIfBackendAlreadyReleased)
                    ? .released(trigger: trigger, reason: reason, receivedAt: .now)
                    : nil)
        } else if triggerMode == .hold {
            releaseEvent = .released(trigger: trigger, reason: reason, receivedAt: .now)
        } else {
            releaseEvent = nil
        }
        state = .active(mode: mode, isPressed: false)
        if let releaseEvent {
            emit(releaseEvent)
        }
    }

    private func emit(_ event: HotkeyEvent) {
        eventContinuation.yield(event)
    }

    private func startWatchdog() {
        watchdogTask?.cancel()
        let interval = watchdogInterval
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                guard !Task.isCancelled, let self else { break }
                guard case .active(_, true) = self.state else { break }
                self.runHoldWatchdogCheck()
            }
        }
    }

    private func stopWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
    }

    private func runHoldWatchdogCheck() {
        guard triggerMode == .hold else { return }
        guard case let .active(mode, true) = state else { return }

        let snapshot = systemInputProbe(trigger)
        if snapshot.isSecureInputEnabled {
            releaseActiveHoldIfNeeded(
                reason: .watchdogRecovery,
                emitFallbackIfBackendAlreadyReleased: false
            )
            return
        }

        let requiredModifiers = trigger.requiredModifiers
        let modifiersStillHeld = snapshot.activeModifiers.contains(requiredModifiers)
        let shouldRelease: Bool
        switch trigger {
        case .keyCombo:
            switch mode {
            case .activeFilter:
                // `.defaultTap` at `.cghidEventTap` swallows the combo keyDown before
                // `.combinedSessionState` observes it, so `isTriggerKeyDown` reads `false`
                // while held. Modifier `flagsChanged` events are not swallowed, so modifier
                // release and Secure Input remain reliable for stuck-hold recovery.
                shouldRelease = !requiredModifiers.isEmpty && !modifiersStillHeld
            case .listenOnly:
                shouldRelease = !snapshot.isTriggerKeyDown || !modifiersStillHeld
            }
        case .modifierOnly:
            shouldRelease = !modifiersStillHeld
        }

        if shouldRelease {
            releaseActiveHoldIfNeeded(
                reason: .watchdogRecovery,
                emitFallbackIfBackendAlreadyReleased: false
            )
        }
    }

    private func startObservingSystemLifecycle() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let appCenter = NotificationCenter.default

        observerTasks = [
            Task { [weak self] in
                for await _ in workspaceCenter.notifications(named: NSWorkspace.willSleepNotification) {
                    guard !Task.isCancelled else { break }
                    self?.releaseActiveHoldIfNeeded(reason: .systemSleepOrLock)
                }
            },
            Task { [weak self] in
                for await _ in workspaceCenter.notifications(named: NSWorkspace.sessionDidResignActiveNotification) {
                    guard !Task.isCancelled else { break }
                    self?.releaseActiveHoldIfNeeded(reason: .systemSleepOrLock)
                }
            },
            Task { [weak self] in
                for await _ in workspaceCenter.notifications(named: NSWorkspace.didWakeNotification) {
                    guard !Task.isCancelled else { break }
                    self?.handleWakeOrActivationNotification()
                }
            },
            Task { [weak self] in
                for await _ in workspaceCenter.notifications(named: NSWorkspace.sessionDidBecomeActiveNotification) {
                    guard !Task.isCancelled else { break }
                    self?.handleWakeOrActivationNotification()
                }
            },
            Task { [weak self] in
                for await _ in appCenter.notifications(named: NSApplication.didBecomeActiveNotification) {
                    guard !Task.isCancelled else { break }
                    self?.handleWakeOrActivationNotification()
                }
            }
        ]
    }

    private func installLocalEscapeMonitor() {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let modifierFlags = event.modifierFlags
            let isAutorepeat = event.isARepeat
            let shouldSwallow: Bool = MainActor.assumeIsolated {
                guard let self else { return false }
                let modifiers = HotkeyModifiers.from(modifierFlags)
                return self.processLocalEscapeKeyDown(
                    keyCode: keyCode,
                    modifiers: modifiers,
                    isAutorepeat: isAutorepeat,
                    isAppActive: NSApp?.isActive ?? false
                )
            }
            return shouldSwallow ? nil : event
        }
        localEscapeMonitorHolder = LocalEventMonitorHolder(monitor)
    }

    private func handleWakeOrActivationNotification() {
        guard state != .stopped else { return }
        refreshPermissionsAndTap()
    }
}

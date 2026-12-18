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
    var events: AsyncStream<HotkeyEvent> { get }
    func startIfAuthorized(allowListenOnlyFallback: Bool)
    func refreshPermissionsAndTap()
    func stopAndCleanUp()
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
    var shouldReenableTap: Bool = false
    var shouldRunRecoveryCheck: Bool = false
    var tapDisabledByUser: Bool = false
}

/// Pure, `Sendable` state machine governing push-to-talk matching, autorepeat filtering,
/// early modifier release swallowing, self-injected event filtering, and `Esc` gating.
struct HotkeyStateMachine: Sendable {
    /// Magic user-data tag (`"HUSH"`) stamped on synthetic events injected by Hush.
    static let syntheticEventUserData: Int64 = 0x4855_5348
    /// Window during which leftover `Space` autorepeats/keyUp are swallowed after `⌥` lifts early.
    static let earlyModifierSwallowWindow: Duration = .milliseconds(500)

    private(set) var trigger: HotkeyTrigger
    private(set) var triggerMode: HotkeyTriggerMode
    var isDictationActive: Bool
    private(set) var isPressed: Bool = false

    private var activeComboKeyCode: UInt16?
    private var swallowingReleasedKeyCode: UInt16?
    private var swallowingKeyUpDeadline: ContinuousClock.Instant?
    private var swallowingEscapeKeyUpUntil: ContinuousClock.Instant?

    init(
        trigger: HotkeyTrigger = .optionSpace,
        triggerMode: HotkeyTriggerMode = .toggle,
        isDictationActive: Bool = false
    ) {
        self.trigger = trigger
        self.triggerMode = triggerMode
        self.isDictationActive = isDictationActive
    }

    mutating func process(_ rawEvent: HotkeyRawEvent) -> HotkeyStateMachineOutput {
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

        if let escapeOutput = handleEscapeIfApplicable(rawEvent, maskedModifiers: maskedModifiers) {
            return escapeOutput
        }

        if let leftoverOutput = handlePostEarlyReleaseSwallow(rawEvent, maskedModifiers: maskedModifiers) {
            return leftoverOutput
        }

        switch trigger {
        case let .keyCombo(targetKeyCode, requiredModifiers):
            return processKeyCombo(
                rawEvent,
                targetKeyCode: targetKeyCode,
                requiredModifiers: requiredModifiers.intersection(.relevantMask),
                maskedModifiers: maskedModifiers
            )
        case let .modifierOnly(targetKeyCode, requiredModifier):
            return processModifierOnly(
                rawEvent,
                targetKeyCode: targetKeyCode,
                requiredModifier: requiredModifier.intersection(.relevantMask),
                maskedModifiers: maskedModifiers
            )
        }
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
    }

    private mutating func handleEscapeIfApplicable(
        _ rawEvent: HotkeyRawEvent,
        maskedModifiers: HotkeyModifiers
    ) -> HotkeyStateMachineOutput? {
        guard rawEvent.keyCode == UInt16(kVK_Escape) else { return nil }

        if rawEvent.kind == .keyUp, swallowingEscapeKeyUpUntil != nil {
            swallowingEscapeKeyUpUntil = nil
            return HotkeyStateMachineOutput(shouldSwallow: true)
        }

        guard isDictationActive else { return nil }

        let allowedModifiers = maskedModifiers.subtracting(trigger.requiredModifiers).isEmpty
        guard allowedModifiers else { return nil }

        switch rawEvent.kind {
        case .keyDown:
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
            guard !maskedModifiers.contains(requiredModifier) else {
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
    func updateTriggerMode(_ triggerMode: HotkeyTriggerMode) -> HotkeyEvent?
    func updateDictationActive(_ isActive: Bool)
    func forceRelease(reason: HotkeyReleaseReason) -> HotkeyEvent?
    func stop()
}

/// Thread-safe `CGEventTap` backend running on a dedicated `.userInteractive` `CFRunLoop` thread.
private final class CGEventTapBackend: HotkeyTapBackend, @unchecked Sendable {
    struct LockedState: Sendable {
        var machine: HotkeyStateMachine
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
        isDictationActive: Bool,
        signalContinuation: AsyncStream<HotkeyTapSignal>.Continuation
    ) {
        self.mode = mode
        self.stateLock = OSAllocatedUnfairLock(
            initialState: LockedState(
                machine: HotkeyStateMachine(
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive
                )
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
        isDictationActive: Bool,
        signalContinuation: AsyncStream<HotkeyTapSignal>.Continuation
    ) -> CGEventTapBackend? {
        let backend = CGEventTapBackend(
            mode: mode,
            trigger: trigger,
            triggerMode: triggerMode,
            isDictationActive: isDictationActive,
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

    func forceRelease(reason: HotkeyReleaseReason) -> HotkeyEvent? {
        let now = ContinuousClock.now
        return stateLock.withLock { state in
            state.machine.forceRelease(reason: reason, at: now)
        }
    }

    func stop() {
        stateLock.withLock { state in
            state.isStopping = true
        }
        let (port, loop) = handleLock.withLock {
            let handles = (tapPort, runLoop)
            tapPort = nil
            runLoop = nil
            return handles
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop {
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
            let stoppedEarly = self.stateLock.withLock { $0.isStopping }
            if stoppedEarly {
                CFMachPortInvalidate(port)
                startupBox.withLock { $0 = false }
                startupSemaphore.signal()
                return
            }

            self.handleLock.withLock {
                self.tapPort = port
                self.runLoop = currentRunLoop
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

        let (output, isStopping) = stateLock.withLock { state -> (HotkeyStateMachineOutput, Bool) in
            if state.isStopping {
                return (HotkeyStateMachineOutput(shouldSwallow: false), true)
            }
            return (state.machine.process(rawEvent), false)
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
    private static let escapeDeduplicationWindow: Duration = .milliseconds(50)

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
    private var allowListenOnlyFallback: Bool = false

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

    convenience init(
        permissionsService: (any PermissionProviding)? = nil,
        trigger: HotkeyTrigger = .optionSpace,
        triggerMode: HotkeyTriggerMode = .toggle,
        observeSystemNotifications: Bool = true
    ) {
        self.init(
            permissionsService: permissionsService,
            trigger: trigger,
            triggerMode: triggerMode,
            observeSystemNotifications: observeSystemNotifications,
            watchdogInterval: .milliseconds(150),
            systemInputProbe: { HotkeySystemInputSnapshot.live(for: $0) },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                CGEventTapBackend.start(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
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
        observeSystemNotifications: Bool = true,
        watchdogInterval: Duration = .milliseconds(150),
        systemInputProbe: @escaping SystemInputProbe,
        backendFactory: @escaping BackendFactory
    ) {
        self.permissionsService = permissionsService ?? PermissionsService()
        self.trigger = trigger
        self.triggerMode = triggerMode
        self.watchdogInterval = watchdogInterval
        self.systemInputProbe = systemInputProbe
        self.backendFactory = backendFactory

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

    deinit {
        for task in observerTasks {
            task.cancel()
        }
        watchdogTask?.cancel()
        signalTask?.cancel()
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

        guard let newBackend = backendFactory(desiredMode, trigger, triggerMode, isDictationActive, continuation) else {
            continuation.finish()
            state = .failed("Unable to create global keyboard event tap.")
            return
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
              keyCode == UInt16(kVK_Escape),
              modifiers.intersection(.relevantMask).subtracting(trigger.requiredModifiers).isEmpty else {
            return false
        }

        if isAutorepeat {
            return true
        }

        emitEscapeIfNotDuplicate(at: receivedAt)
        return true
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
                let modifiers = Self.hotkeyModifiers(from: modifierFlags)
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

    private static func hotkeyModifiers(from flags: NSEvent.ModifierFlags) -> HotkeyModifiers {
        var result: HotkeyModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.function) { result.insert(.fn) }
        return result
    }

    private func handleWakeOrActivationNotification() {
        guard state != .stopped else { return }
        refreshPermissionsAndTap()
    }
}

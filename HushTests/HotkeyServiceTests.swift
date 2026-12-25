import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import Hush

@MainActor
private final class MockSnapshotBox {
    var snapshot: HotkeySystemInputSnapshot

    init(_ snapshot: HotkeySystemInputSnapshot) {
        self.snapshot = snapshot
    }
}

@MainActor
private final class MockPermissionsProvider: PermissionProviding {
    var isMicrophoneAuthorized: Bool
    var isAccessibilityTrusted: Bool
    var hasInputMonitoringAccess: Bool
    private(set) var refreshCount = 0

    init(
        isMicrophoneAuthorized: Bool = true,
        isAccessibilityTrusted: Bool = false,
        hasInputMonitoringAccess: Bool = false
    ) {
        self.isMicrophoneAuthorized = isMicrophoneAuthorized
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.hasInputMonitoringAccess = hasInputMonitoringAccess
    }

    func refreshAllStatuses() {
        refreshCount += 1
    }
}

private final class MockHotkeyTapBackend: HotkeyTapBackend, @unchecked Sendable {
    let mode: HotkeyTapMode
    private let lock = NSLock()
    private var _isTapEnabled: Bool = true
    private var _stopCount: Int = 0
    private var _blockReturnHistory: [Bool] = []
    private var machine: HotkeyStateMachine
    private let signalContinuation: AsyncStream<HotkeyTapSignal>.Continuation

    init(
        mode: HotkeyTapMode,
        trigger: HotkeyTrigger,
        triggerMode: HotkeyTriggerMode = .toggle,
        isDictationActive: Bool,
        signalContinuation: AsyncStream<HotkeyTapSignal>.Continuation
    ) {
        self.mode = mode
        self.machine = HotkeyStateMachine(
            trigger: trigger,
            triggerMode: triggerMode,
            isDictationActive: isDictationActive
        )
        self.signalContinuation = signalContinuation
    }

    var isTapEnabled: Bool {
        lock.withLock { _isTapEnabled }
    }

    var stopCount: Int {
        lock.withLock { _stopCount }
    }

    var blockReturnHistory: [Bool] {
        lock.withLock { _blockReturnHistory }
    }

    func setTapEnabled(_ enabled: Bool) {
        lock.withLock { _isTapEnabled = enabled }
    }

    func updateTrigger(_ trigger: HotkeyTrigger) -> HotkeyEvent? {
        lock.withLock {
            machine.updateTrigger(trigger, at: .now)
        }
    }

    func updateRewriteBinding(_ binding: HotkeyBinding?) {
        lock.withLock {
            machine.updateRewriteBinding(binding)
        }
    }

    func updateTriggerMode(_ triggerMode: HotkeyTriggerMode) -> HotkeyEvent? {
        lock.withLock {
            machine.updateTriggerMode(triggerMode, at: .now)
        }
    }

    func updateDictationActive(_ isActive: Bool) {
        lock.withLock {
            machine.isDictationActive = isActive
        }
    }

    func updateActiveTargetPID(_ pid: pid_t?) {}

    func updateBlockReturnWhileLiveTyping(_ enabled: Bool) {
        lock.withLock {
            _blockReturnHistory.append(enabled)
        }
    }

    func updateShouldCaptureEscape(_ predicate: (@Sendable () -> Bool)?) {
        lock.withLock {
            machine.shouldCaptureEscape = predicate
        }
    }

    func forceRelease(reason: HotkeyReleaseReason) -> HotkeyEvent? {
        lock.withLock {
            machine.forceRelease(reason: reason, at: .now)
        }
    }

    func stop() {
        lock.withLock {
            _isTapEnabled = false
            _stopCount += 1
        }
        signalContinuation.finish()
    }

    @discardableResult
    func simulateRawEvent(_ rawEvent: HotkeyRawEvent) -> HotkeyStateMachineOutput {
        let output = lock.withLock {
            machine.process(rawEvent)
        }
        for event in output.events {
            signalContinuation.yield(.event(event))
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
        return output
    }
}

@MainActor
final class HotkeyServiceTests: XCTestCase {
    // MARK: - HotkeyStateMachine Unit Tests

    func testOptionSpacePressAndNormalReleaseSwallowsMatchingEvents() {
        var machine = HotkeyStateMachine(trigger: .optionSpace, triggerMode: .hold, isDictationActive: false)
        let t0 = ContinuousClock.now

        let press = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0
        ))
        XCTAssertTrue(press.shouldSwallow)
        XCTAssertEqual(press.events, [.pressed(trigger: .optionSpace, receivedAt: t0)])
        XCTAssertTrue(machine.isPressed)

        let unrelated = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_ANSI_A),
            modifiers: .option,
            receivedAt: t0 + .milliseconds(20)
        ))
        XCTAssertFalse(unrelated.shouldSwallow)
        XCTAssertTrue(unrelated.events.isEmpty)

        let release = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0 + .milliseconds(200)
        ))
        XCTAssertTrue(release.shouldSwallow)
        XCTAssertEqual(
            release.events,
            [.released(trigger: .optionSpace, reason: .normal, receivedAt: t0 + .milliseconds(200))]
        )
        XCTAssertFalse(machine.isPressed)
    }

    func testNonRelevantFlagsIgnoredWhileExtraModifiersRejected() {
        var machine = HotkeyStateMachine(trigger: .optionSpace)
        let t0 = ContinuousClock.now

        // Extra relevant modifier (Command + Option + Space) must not match Option+Space.
        let extraRelevant = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: [.option, .command],
            receivedAt: t0
        ))
        XCTAssertFalse(extraRelevant.shouldSwallow)
        XCTAssertTrue(extraRelevant.events.isEmpty)
        XCTAssertFalse(machine.isPressed)

        // Non-relevant flag bits (Caps Lock / numeric pad) must be masked away.
        let withCapsLock = HotkeyModifiers(
            rawValue: CGEventFlags.maskAlternate.rawValue | CGEventFlags.maskAlphaShift.rawValue
        )
        let matched = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: withCapsLock,
            receivedAt: t0 + .milliseconds(10)
        ))
        XCTAssertTrue(matched.shouldSwallow)
        XCTAssertEqual(matched.events, [.pressed(trigger: .optionSpace, receivedAt: t0 + .milliseconds(10))])
    }

    func testAutorepeatWhileHeldIsSwallowedWithoutDuplicatePress() {
        var machine = HotkeyStateMachine(trigger: .optionSpace)
        let t0 = ContinuousClock.now

        _ = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0
        ))

        let repeatOutput = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            isAutorepeat: true,
            receivedAt: t0 + .milliseconds(100)
        ))
        XCTAssertTrue(repeatOutput.shouldSwallow)
        XCTAssertTrue(repeatOutput.events.isEmpty)
        XCTAssertTrue(machine.isPressed)
    }

    func testEarlyModifierReleaseEndsHoldAndSwallowsLingeringSpaceEvents() {
        var machine = HotkeyStateMachine(trigger: .optionSpace, triggerMode: .hold)
        let t0 = ContinuousClock.now

        _ = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0
        ))

        // User releases Option 10ms before lifting Space.
        let modifierUp = machine.process(HotkeyRawEvent(
            kind: .flagsChanged,
            keyCode: UInt16(kVK_Option),
            modifiers: [],
            receivedAt: t0 + .milliseconds(120)
        ))
        XCTAssertFalse(modifierUp.shouldSwallow)
        XCTAssertEqual(
            modifierUp.events,
            [.released(trigger: .optionSpace, reason: .modifierReleased, receivedAt: t0 + .milliseconds(120))]
        )
        XCTAssertFalse(machine.isPressed)

        // Lingering Space autorepeat must still be swallowed so it doesn't type a space.
        let lingeringRepeat = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: [],
            isAutorepeat: true,
            receivedAt: t0 + .milliseconds(130)
        ))
        XCTAssertTrue(lingeringRepeat.shouldSwallow)
        XCTAssertTrue(lingeringRepeat.events.isEmpty)

        // Matching Space keyUp must be swallowed and clear the swallow window.
        let lingeringKeyUp = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Space),
            modifiers: [],
            receivedAt: t0 + .milliseconds(140)
        ))
        XCTAssertTrue(lingeringKeyUp.shouldSwallow)
        XCTAssertTrue(lingeringKeyUp.events.isEmpty)

        // Subsequent normal Space typing passes through untouched.
        let normalSpace = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: [],
            receivedAt: t0 + .milliseconds(160)
        ))
        XCTAssertFalse(normalSpace.shouldSwallow)
        XCTAssertTrue(normalSpace.events.isEmpty)
    }

    func testEarlyModifierReleaseSwallowWindowExpiresAfter500Milliseconds() {
        var machine = HotkeyStateMachine(trigger: .optionSpace, triggerMode: .hold)
        let t0 = ContinuousClock.now

        _ = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0
        ))
        _ = machine.process(HotkeyRawEvent(
            kind: .flagsChanged,
            keyCode: UInt16(kVK_Option),
            modifiers: [],
            receivedAt: t0 + .milliseconds(50)
        ))

        let expiredKeyUp = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Space),
            modifiers: [],
            receivedAt: t0 + .milliseconds(600)
        ))
        XCTAssertFalse(expiredKeyUp.shouldSwallow)
    }

    func testSelfInjectedSyntheticEventsAreIgnored() {
        var machine = HotkeyStateMachine(trigger: .optionSpace, isDictationActive: true)
        let t0 = ContinuousClock.now

        let syntheticCombo = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            userData: HotkeyStateMachine.syntheticEventUserData,
            receivedAt: t0
        ))
        XCTAssertFalse(syntheticCombo.shouldSwallow)
        XCTAssertTrue(syntheticCombo.events.isEmpty)
        XCTAssertFalse(machine.isPressed)

        let syntheticEscape = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            userData: HotkeyStateMachine.syntheticEventUserData,
            receivedAt: t0 + .milliseconds(10)
        ))
        XCTAssertFalse(syntheticEscape.shouldSwallow)
        XCTAssertTrue(syntheticEscape.events.isEmpty)
    }

    func testEscapeGatingOnlyCancelsWhileDictationActive() {
        var machine = HotkeyStateMachine(trigger: .optionSpace, isDictationActive: false)
        let t0 = ContinuousClock.now

        let inactiveEsc = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0
        ))
        XCTAssertFalse(inactiveEsc.shouldSwallow)
        XCTAssertTrue(inactiveEsc.events.isEmpty)

        machine.isDictationActive = true

        // System shortcuts like Command+Option+Escape (Force Quit) must not be swallowed.
        let forceQuitEsc = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [.command, .option],
            receivedAt: t0 + .milliseconds(10)
        ))
        XCTAssertFalse(forceQuitEsc.shouldSwallow)
        XCTAssertTrue(forceQuitEsc.events.isEmpty)

        let activeEscDown = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0 + .milliseconds(20)
        ))
        XCTAssertTrue(activeEscDown.shouldSwallow)
        XCTAssertEqual(activeEscDown.events, [.cancelledByEscape(receivedAt: t0 + .milliseconds(20))])

        // Even after coordinator clears isDictationActive, the matching Esc keyUp is still swallowed.
        machine.isDictationActive = false
        let matchingEscUp = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0 + .milliseconds(50)
        ))
        XCTAssertTrue(matchingEscUp.shouldSwallow)
        XCTAssertTrue(matchingEscUp.events.isEmpty)
    }

    func testEscapeWhileHoldingOptionSpaceCancelsAndSwallowsSpaceKeyUp() {
        var machine = HotkeyStateMachine(trigger: .optionSpace, isDictationActive: true)
        let t0 = ContinuousClock.now

        _ = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0
        ))

        let escWhileHolding = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: .option,
            receivedAt: t0 + .milliseconds(40)
        ))
        XCTAssertTrue(escWhileHolding.shouldSwallow)
        XCTAssertEqual(escWhileHolding.events, [.cancelledByEscape(receivedAt: t0 + .milliseconds(40))])
        XCTAssertFalse(machine.isPressed)

        let subsequentSpaceUp = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0 + .milliseconds(80)
        ))
        XCTAssertTrue(subsequentSpaceUp.shouldSwallow)
        XCTAssertTrue(subsequentSpaceUp.events.isEmpty)
    }

    func testModifierOnlyTriggersRightCommandRightOptionAndFn() {
        let cases: [(HotkeyTrigger, UInt16, HotkeyModifiers, UInt16)] = [
            (.rightCommand, UInt16(kVK_RightCommand), .command, UInt16(kVK_Command)),
            (.rightOption, UInt16(kVK_RightOption), .option, UInt16(kVK_Option)),
            (.fn, UInt16(kVK_Function), .fn, UInt16(kVK_Command))
        ]

        for (trigger, targetKeyCode, modifierFlag, wrongKeyCode) in cases {
            var machine = HotkeyStateMachine(trigger: trigger, triggerMode: .hold)
            let t0 = ContinuousClock.now

            // Wrong physical key (e.g. Left Command instead of Right Command) must not trigger.
            let wrongKey = machine.process(HotkeyRawEvent(
                kind: .flagsChanged,
                keyCode: wrongKeyCode,
                modifiers: modifierFlag,
                receivedAt: t0
            ))
            XCTAssertTrue(wrongKey.events.isEmpty)
            XCTAssertFalse(machine.isPressed)

            let press = machine.process(HotkeyRawEvent(
                kind: .flagsChanged,
                keyCode: targetKeyCode,
                modifiers: modifierFlag,
                receivedAt: t0 + .milliseconds(10)
            ))
            XCTAssertFalse(press.shouldSwallow)
            XCTAssertEqual(press.events, [.pressed(trigger: trigger, receivedAt: t0 + .milliseconds(10))])
            XCTAssertTrue(machine.isPressed)

            let release = machine.process(HotkeyRawEvent(
                kind: .flagsChanged,
                keyCode: targetKeyCode,
                modifiers: [],
                receivedAt: t0 + .milliseconds(150)
            ))
            XCTAssertFalse(release.shouldSwallow)
            XCTAssertEqual(
                release.events,
                [.released(trigger: trigger, reason: .normal, receivedAt: t0 + .milliseconds(150))]
            )
            XCTAssertFalse(machine.isPressed)
        }
    }

    func testTapDisabledSignals() {
        var machine = HotkeyStateMachine(trigger: .optionSpace)
        let timeoutOutput = machine.process(HotkeyRawEvent(kind: .tapDisabledByTimeout))
        XCTAssertTrue(timeoutOutput.shouldReenableTap)
        XCTAssertTrue(timeoutOutput.shouldRunRecoveryCheck)
        XCTAssertFalse(timeoutOutput.tapDisabledByUser)

        let userOutput = machine.process(HotkeyRawEvent(kind: .tapDisabledByUserInput))
        XCTAssertFalse(userOutput.shouldReenableTap)
        XCTAssertTrue(userOutput.tapDisabledByUser)
    }

    // MARK: - HotkeyService Lifecycle & Watchdog Tests

    func testStartIfAuthorizedEntersPermissionRequiredWithoutCreatingTapWhenUntrusted() {
        let permissions = MockPermissionsProvider(
            isAccessibilityTrusted: false,
            hasInputMonitoringAccess: false
        )
        var createdCount = 0

        let service = HotkeyService(
            permissionsService: permissions,
            observeSystemNotifications: false,
            systemInputProbe: { _ in
                HotkeySystemInputSnapshot(isSecureInputEnabled: false, activeModifiers: [], isTriggerKeyDown: false)
            },
            backendFactory: { _, _, _, _, _ in
                createdCount += 1
                return nil
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: false)
        XCTAssertEqual(service.state, .permissionRequired(accessibility: false, inputMonitoring: false))
        XCTAssertEqual(createdCount, 0)

        // Input Monitoring alone is insufficient when listen-only fallback is disabled.
        permissions.hasInputMonitoringAccess = true
        service.refreshPermissionsAndTap()
        XCTAssertEqual(service.state, .permissionRequired(accessibility: false, inputMonitoring: true))
        XCTAssertEqual(createdCount, 0)
    }

    func testListenOnlyFallbackAndUpgradeToActiveFilter() {
        let permissions = MockPermissionsProvider(
            isAccessibilityTrusted: false,
            hasInputMonitoringAccess: true
        )
        var backends: [MockHotkeyTapBackend] = []

        let service = HotkeyService(
            permissionsService: permissions,
            observeSystemNotifications: false,
            systemInputProbe: { _ in
                HotkeySystemInputSnapshot(isSecureInputEnabled: false, activeModifiers: [], isTriggerKeyDown: false)
            },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                backends.append(backend)
                return backend
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: true)
        XCTAssertEqual(service.state, .active(mode: .listenOnly, isPressed: false))
        XCTAssertEqual(backends.count, 1)
        XCTAssertEqual(backends[0].stopCount, 0)

        // Once Accessibility is granted, refreshPermissionsAndTap upgrades to .activeFilter.
        permissions.isAccessibilityTrusted = true
        service.refreshPermissionsAndTap()
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: false))
        XCTAssertEqual(backends.count, 2)
        XCTAssertEqual(backends[0].stopCount, 1)
        XCTAssertEqual(backends[1].mode, .activeFilter)
    }

    func testWatchdogReleasesStuckHoldWhenKeyReleasedOrSecureInputEnabled() async {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?
        let snapshotBox = MockSnapshotBox(
            HotkeySystemInputSnapshot(
                isSecureInputEnabled: false,
                activeModifiers: .option,
                isTriggerKeyDown: true
            )
        )

        let service = HotkeyService(
            permissionsService: permissions,
            triggerMode: .hold,
            observeSystemNotifications: false,
            watchdogInterval: .milliseconds(20),
            systemInputProbe: { _ in snapshotBox.snapshot },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend to be created")
        }

        var iterator = service.events.makeAsyncIterator()

        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))

        let firstEvent = await iterator.next()
        guard case .pressed(let trigger, _) = firstEvent else {
            return XCTFail("Expected pressed event, got \(String(describing: firstEvent))")
        }
        XCTAssertEqual(trigger, .optionSpace)
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: true))

        // Simulate Secure Input becoming enabled mid-hold, swallowing the physical keyUp.
        snapshotBox.snapshot = HotkeySystemInputSnapshot(
            isSecureInputEnabled: true,
            activeModifiers: .option,
            isTriggerKeyDown: true
        )

        let recoveryEvent = await iterator.next()
        guard case let .released(releasedTrigger, reason, _) = recoveryEvent else {
            return XCTFail("Expected watchdog released event, got \(String(describing: recoveryEvent))")
        }
        XCTAssertEqual(releasedTrigger, .optionSpace)
        XCTAssertEqual(reason, .watchdogRecovery)
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: false))

        service.stopAndCleanUp()
        XCTAssertEqual(service.state, .stopped)
    }

    func testTimeoutRecoveryCheckAndUserDisableHandling() async {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?
        let snapshotBox = MockSnapshotBox(
            HotkeySystemInputSnapshot(
                isSecureInputEnabled: false,
                activeModifiers: .option,
                isTriggerKeyDown: true
            )
        )

        let service = HotkeyService(
            permissionsService: permissions,
            triggerMode: .hold,
            observeSystemNotifications: false,
            watchdogInterval: .seconds(10),
            systemInputProbe: { _ in snapshotBox.snapshot },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend to be created")
        }

        var iterator = service.events.makeAsyncIterator()
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))
        _ = await iterator.next()

        // Physical key lifted while tap was timed out; timeout recovery check should release immediately.
        snapshotBox.snapshot = HotkeySystemInputSnapshot(
            isSecureInputEnabled: false,
            activeModifiers: [],
            isTriggerKeyDown: false
        )
        backend.simulateRawEvent(HotkeyRawEvent(kind: .tapDisabledByTimeout))

        let recoveredEvent = await iterator.next()
        guard case let .released(_, reason, _) = recoveredEvent else {
            return XCTFail("Expected watchdogRecovery release, got \(String(describing: recoveredEvent))")
        }
        XCTAssertEqual(reason, .watchdogRecovery)

        // If user/TCC revokes Accessibility and tapDisabledByUserInput arrives, enter permissionRequired.
        permissions.isAccessibilityTrusted = false
        backend.simulateRawEvent(HotkeyRawEvent(kind: .tapDisabledByUserInput))
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(service.state, .permissionRequired(accessibility: false, inputMonitoring: false))
        XCTAssertEqual(backend.stopCount, 1)
    }

    func testStopAndCleanUpReleasesHeldTriggerAndStopsBackend() async {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?

        let service = HotkeyService(
            permissionsService: permissions,
            triggerMode: .hold,
            observeSystemNotifications: false,
            watchdogInterval: .seconds(10),
            systemInputProbe: { _ in
                HotkeySystemInputSnapshot(isSecureInputEnabled: false, activeModifiers: .option, isTriggerKeyDown: true)
            },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend")
        }

        var iterator = service.events.makeAsyncIterator()
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))
        _ = await iterator.next()
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: true))

        service.stopAndCleanUp()

        let releaseEvent = await iterator.next()
        guard case let .released(_, reason, _) = releaseEvent else {
            return XCTFail("Expected tapReconfigured release, got \(String(describing: releaseEvent))")
        }
        XCTAssertEqual(reason, .tapReconfigured)
        XCTAssertEqual(backend.stopCount, 1)
        XCTAssertEqual(service.state, .stopped)
    }

    func testEscapeGatingThroughHotkeyService() async {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?

        let service = HotkeyService(
            permissionsService: permissions,
            observeSystemNotifications: false,
            watchdogInterval: .seconds(10),
            systemInputProbe: { _ in
                HotkeySystemInputSnapshot(isSecureInputEnabled: false, activeModifiers: [], isTriggerKeyDown: false)
            },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend")
        }

        // Esc when dictation is inactive must pass through without emitting cancelledByEscape.
        let inactiveEsc = backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: []
        ))
        XCTAssertFalse(inactiveEsc.shouldSwallow)
        XCTAssertTrue(inactiveEsc.events.isEmpty)

        // Enabling isDictationActive updates the backend immediately.
        service.isDictationActive = true
        var iterator = service.events.makeAsyncIterator()

        let activeEsc = backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: []
        ))
        XCTAssertTrue(activeEsc.shouldSwallow)

        let emitted = await iterator.next()
        guard case .cancelledByEscape = emitted else {
            return XCTFail("Expected cancelledByEscape, got \(String(describing: emitted))")
        }

        service.stopAndCleanUp()
    }

    func testActiveFilterHoldIgnoresSwallowedTriggerKeyStateUntilNormalRelease() async {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?
        let snapshotBox = MockSnapshotBox(
            HotkeySystemInputSnapshot(
                isSecureInputEnabled: false,
                activeModifiers: .option,
                isTriggerKeyDown: false
            )
        )

        let service = HotkeyService(
            permissionsService: permissions,
            triggerMode: .hold,
            observeSystemNotifications: false,
            watchdogInterval: .milliseconds(20),
            systemInputProbe: { _ in snapshotBox.snapshot },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend to be created")
        }

        var iterator = service.events.makeAsyncIterator()
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))

        let pressedEvent = await iterator.next()
        guard case .pressed(.optionSpace, _) = pressedEvent else {
            return XCTFail("Expected pressed event, got \(String(describing: pressedEvent))")
        }
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: true))

        // Wait across multiple watchdog ticks while isTriggerKeyDown stays false (swallowed by .defaultTap).
        try? await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: true))

        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))

        let releasedEvent = await iterator.next()
        guard case let .released(releasedTrigger, reason, _) = releasedEvent else {
            return XCTFail("Expected normal release event, got \(String(describing: releasedEvent))")
        }
        XCTAssertEqual(releasedTrigger, .optionSpace)
        XCTAssertEqual(reason, .normal)
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: false))

        service.stopAndCleanUp()
    }

    func testActiveFilterWatchdogReleasesWhenModifierReleasedOrSecureInputEnabled() async {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?
        let snapshotBox = MockSnapshotBox(
            HotkeySystemInputSnapshot(
                isSecureInputEnabled: false,
                activeModifiers: .option,
                isTriggerKeyDown: false
            )
        )

        let service = HotkeyService(
            permissionsService: permissions,
            triggerMode: .hold,
            observeSystemNotifications: false,
            watchdogInterval: .milliseconds(20),
            systemInputProbe: { _ in snapshotBox.snapshot },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend to be created")
        }

        var iterator = service.events.makeAsyncIterator()

        // First hold: releasing Option triggers watchdogRecovery even though isTriggerKeyDown was false.
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))
        _ = await iterator.next()
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: true))

        snapshotBox.snapshot = HotkeySystemInputSnapshot(
            isSecureInputEnabled: false,
            activeModifiers: [],
            isTriggerKeyDown: false
        )

        let modifierRecovery = await iterator.next()
        guard case let .released(firstTrigger, firstReason, _) = modifierRecovery else {
            return XCTFail("Expected watchdogRecovery after modifier release, got \(String(describing: modifierRecovery))")
        }
        XCTAssertEqual(firstTrigger, .optionSpace)
        XCTAssertEqual(firstReason, .watchdogRecovery)
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: false))

        // Second hold: enabling Secure Input triggers watchdogRecovery while Option remains held.
        snapshotBox.snapshot = HotkeySystemInputSnapshot(
            isSecureInputEnabled: false,
            activeModifiers: .option,
            isTriggerKeyDown: false
        )
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))
        _ = await iterator.next()
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: true))

        snapshotBox.snapshot = HotkeySystemInputSnapshot(
            isSecureInputEnabled: true,
            activeModifiers: .option,
            isTriggerKeyDown: false
        )

        let secureInputRecovery = await iterator.next()
        guard case let .released(secondTrigger, secondReason, _) = secureInputRecovery else {
            return XCTFail("Expected watchdogRecovery on Secure Input, got \(String(describing: secureInputRecovery))")
        }
        XCTAssertEqual(secondTrigger, .optionSpace)
        XCTAssertEqual(secondReason, .watchdogRecovery)
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: false))

        service.stopAndCleanUp()
    }

    func testListenOnlyWatchdogReleasesWhenTriggerKeyReleasedEvenIfModifierHeld() async {
        let permissions = MockPermissionsProvider(
            isAccessibilityTrusted: false,
            hasInputMonitoringAccess: true
        )
        var createdBackend: MockHotkeyTapBackend?
        let snapshotBox = MockSnapshotBox(
            HotkeySystemInputSnapshot(
                isSecureInputEnabled: false,
                activeModifiers: .option,
                isTriggerKeyDown: true
            )
        )

        let service = HotkeyService(
            permissionsService: permissions,
            triggerMode: .hold,
            observeSystemNotifications: false,
            watchdogInterval: .milliseconds(20),
            systemInputProbe: { _ in snapshotBox.snapshot },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: true)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend to be created")
        }

        var iterator = service.events.makeAsyncIterator()
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))
        _ = await iterator.next()
        XCTAssertEqual(service.state, .active(mode: .listenOnly, isPressed: true))

        // In .listenOnly mode, Space is not swallowed, so keyUp loss is caught via isTriggerKeyDown == false.
        snapshotBox.snapshot = HotkeySystemInputSnapshot(
            isSecureInputEnabled: false,
            activeModifiers: .option,
            isTriggerKeyDown: false
        )

        let releasedEvent = await iterator.next()
        guard case let .released(releasedTrigger, reason, _) = releasedEvent else {
            return XCTFail("Expected watchdogRecovery in listenOnly mode, got \(String(describing: releasedEvent))")
        }
        XCTAssertEqual(releasedTrigger, .optionSpace)
        XCTAssertEqual(reason, .watchdogRecovery)

        service.stopAndCleanUp()
    }

    // MARK: - Toggle Mode & Bulletproof Esc Tests

    func testToggleModeStateMachinePressesWithoutReleaseAndSwallowsEarlyModifierSpaceKeyUp() {
        var machine = HotkeyStateMachine(trigger: .optionSpace, triggerMode: .toggle, isDictationActive: false)
        let t0 = ContinuousClock.now

        // First press emits .pressed and swallows keyDown.
        let press1 = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0
        ))
        XCTAssertTrue(press1.shouldSwallow)
        XCTAssertEqual(press1.events, [.pressed(trigger: .optionSpace, receivedAt: t0)])
        XCTAssertTrue(machine.isPressed)

        // Autorepeat while held is swallowed with no event.
        let repeat1 = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            isAutorepeat: true,
            receivedAt: t0 + .milliseconds(40)
        ))
        XCTAssertTrue(repeat1.shouldSwallow)
        XCTAssertTrue(repeat1.events.isEmpty)

        // Lifting Option slightly before Space does NOT emit .released, and swallows lingering Space keyUp.
        let modUp = machine.process(HotkeyRawEvent(
            kind: .flagsChanged,
            keyCode: UInt16(kVK_Option),
            modifiers: [],
            receivedAt: t0 + .milliseconds(80)
        ))
        XCTAssertFalse(modUp.shouldSwallow)
        XCTAssertTrue(modUp.events.isEmpty)
        XCTAssertTrue(modUp.didReleasePhysicalKey)
        XCTAssertFalse(machine.isPressed)

        let spaceUpAfterMod = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Space),
            modifiers: [],
            receivedAt: t0 + .milliseconds(95)
        ))
        XCTAssertTrue(spaceUpAfterMod.shouldSwallow)
        XCTAssertTrue(spaceUpAfterMod.events.isEmpty)

        // Second press of Option+Space emits .pressed again (to finish & paste).
        let press2 = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0 + .milliseconds(2000)
        ))
        XCTAssertTrue(press2.shouldSwallow)
        XCTAssertEqual(press2.events, [.pressed(trigger: .optionSpace, receivedAt: t0 + .milliseconds(2000))])
        XCTAssertTrue(machine.isPressed)

        // Normal Space keyUp while Option is still held swallows keyUp and emits NO .released.
        let spaceUp2 = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0 + .milliseconds(2080)
        ))
        XCTAssertTrue(spaceUp2.shouldSwallow)
        XCTAssertTrue(spaceUp2.events.isEmpty)
        XCTAssertTrue(spaceUp2.didReleasePhysicalKey)
        XCTAssertFalse(machine.isPressed)
    }

    func testToggleModeHotkeyServiceDoesNotRunWatchdogAndEmitsTwoPresses() async {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?
        let snapshotBox = MockSnapshotBox(
            HotkeySystemInputSnapshot(
                isSecureInputEnabled: true,
                activeModifiers: [],
                isTriggerKeyDown: false
            )
        )

        let service = HotkeyService(
            permissionsService: permissions,
            trigger: .optionSpace,
            triggerMode: .toggle,
            observeSystemNotifications: false,
            watchdogInterval: .milliseconds(15),
            systemInputProbe: { _ in snapshotBox.snapshot },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        XCTAssertEqual(service.triggerMode, .toggle)
        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend")
        }

        var iterator = service.events.makeAsyncIterator()

        // Press once, then release Space -> .pressed emitted, NO .released emitted.
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))
        let first = await iterator.next()
        guard case .pressed(.optionSpace, _) = first else {
            return XCTFail("Expected first .pressed, got \(String(describing: first))")
        }

        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))

        // Wait well past watchdog interval; no .released event may be emitted.
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(service.state, .active(mode: .activeFilter, isPressed: false))

        // Press again -> second .pressed emitted immediately (not a stale .released!).
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option
        ))
        let second = await iterator.next()
        guard case .pressed(.optionSpace, _) = second else {
            return XCTFail("Expected second .pressed with no intervening .released, got \(String(describing: second))")
        }

        service.stopAndCleanUp()
    }

    func testEscapeWithOrWithoutStrayTriggerModifierEmitsCancelledByEscape() {
        var machine = HotkeyStateMachine(trigger: .optionSpace, triggerMode: .toggle, isDictationActive: true)
        let t0 = ContinuousClock.now

        // Even with isPressed == false (toggle mode) and stray Option still down, Esc cancels & swallows.
        let escWithOption = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: .option,
            receivedAt: t0
        ))
        XCTAssertTrue(escWithOption.shouldSwallow)
        XCTAssertEqual(escWithOption.events, [.cancelledByEscape(receivedAt: t0)])

        // Clean Esc without modifiers also cancels & swallows.
        let cleanEsc = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0 + .milliseconds(100)
        ))
        XCTAssertTrue(cleanEsc.shouldSwallow)
        XCTAssertEqual(cleanEsc.events, [.cancelledByEscape(receivedAt: t0 + .milliseconds(100))])

        // Command+Option+Esc (Force Quit) is still never swallowed.
        let forceQuit = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [.command, .option],
            receivedAt: t0 + .milliseconds(200)
        ))
        XCTAssertFalse(forceQuit.shouldSwallow)
        XCTAssertTrue(forceQuit.events.isEmpty)
    }

    func testLocalEscapeMonitorEmitsAndDeduplicatesWithin50ms() async {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?

        let service = HotkeyService(
            permissionsService: permissions,
            trigger: .optionSpace,
            triggerMode: .toggle,
            observeSystemNotifications: false,
            watchdogInterval: .seconds(10),
            systemInputProbe: { _ in
                HotkeySystemInputSnapshot(isSecureInputEnabled: false, activeModifiers: [], isTriggerKeyDown: false)
            },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend")
        }

        let t0 = ContinuousClock.now
        // Inactive dictation or inactive app -> local monitor passes Esc through.
        XCTAssertFalse(service.processLocalEscapeKeyDown(
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            isAutorepeat: false,
            isAppActive: true,
            receivedAt: t0
        ))

        service.isDictationActive = true
        XCTAssertFalse(service.processLocalEscapeKeyDown(
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            isAutorepeat: false,
            isAppActive: false,
            receivedAt: t0 + .milliseconds(5)
        ))

        var iterator = service.events.makeAsyncIterator()

        // Local monitor captures Esc when Hush is active.
        XCTAssertTrue(service.processLocalEscapeKeyDown(
            keyCode: UInt16(kVK_Escape),
            modifiers: .option,
            isAutorepeat: false,
            isAppActive: true,
            receivedAt: t0 + .milliseconds(10)
        ))

        // Duplicate tap Esc within 50 ms is deduplicated (does NOT emit a second event).
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: .option,
            receivedAt: t0 + .milliseconds(25)
        ))

        // After > 50 ms, a second Esc emits again.
        XCTAssertTrue(service.processLocalEscapeKeyDown(
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            isAutorepeat: false,
            isAppActive: true,
            receivedAt: t0 + .milliseconds(80)
        ))

        let first = await iterator.next()
        XCTAssertEqual(first, .cancelledByEscape(receivedAt: t0 + .milliseconds(10)))

        let second = await iterator.next()
        XCTAssertEqual(second, .cancelledByEscape(receivedAt: t0 + .milliseconds(80)))

        service.stopAndCleanUp()
    }

    // MARK: - Custom HotkeyBinding, Validation & Rewrite Shortcut Tests

    func testHotkeyBindingCodableDisplayStringsAndNormalization() throws {
        let noisyModifiers = HotkeyModifiers(
            rawValue: CGEventFlags.maskControl.rawValue
                | CGEventFlags.maskShift.rawValue
                | CGEventFlags.maskAlphaShift.rawValue
                | CGEventFlags.maskNumericPad.rawValue
        )
        let binding = HotkeyBinding(keyCode: UInt16(kVK_ANSI_R), modifiers: noisyModifiers)

        XCTAssertEqual(binding.normalizedModifiers, [.control, .shift])
        XCTAssertEqual(binding.modifierSymbols, ["⌃", "⇧"])
        XCTAssertEqual(binding.keyDisplayName, "R")
        XCTAssertEqual(binding.displayString, "⌃ ⇧ R")
        XCTAssertFalse(binding.isFunctionKey)

        let data = try JSONEncoder().encode(binding)
        let decoded = try JSONDecoder().decode(HotkeyBinding.self, from: data)
        XCTAssertEqual(decoded, binding)

        XCTAssertEqual(HotkeyBinding.defaultPrimary.displayString, "⌥ Space")
        XCTAssertEqual(HotkeyBinding(keyCode: UInt16(kVK_F18), modifiers: []).displayString, "F18")
        XCTAssertTrue(HotkeyBinding(keyCode: UInt16(kVK_F18), modifiers: []).isFunctionKey)
    }

    func testHotkeyValidationRulesAndConflicts() {
        let primary = HotkeyBinding(keyCode: UInt16(kVK_ANSI_D), modifiers: [.control, .shift])

        // Valid custom combo and bare function key succeed.
        XCTAssertEqual(HotkeyValidation.validate(primary, role: .primary), .success(primary))
        let f18 = HotkeyBinding(keyCode: UInt16(kVK_F18), modifiers: [])
        XCTAssertEqual(HotkeyValidation.validate(f18, role: .primary), .success(f18))

        // Escape is always rejected.
        let esc = HotkeyBinding(keyCode: UInt16(kVK_Escape), modifiers: .option)
        XCTAssertEqual(HotkeyValidation.validate(esc, role: .primary), .failure(.escapeReserved))

        // Bare non-function key is rejected.
        let bareA = HotkeyBinding(keyCode: UInt16(kVK_ANSI_A), modifiers: [])
        XCTAssertEqual(HotkeyValidation.validate(bareA, role: .primary), .failure(.modifierRequired))

        // System-reserved shortcuts are rejected with human-readable reasons.
        let reservedCombos: [HotkeyBinding] = [
            HotkeyBinding(keyCode: UInt16(kVK_ANSI_Q), modifiers: .command),
            HotkeyBinding(keyCode: UInt16(kVK_Tab), modifiers: .command),
            HotkeyBinding(keyCode: UInt16(kVK_Space), modifiers: .command),
            HotkeyBinding(keyCode: UInt16(kVK_Space), modifiers: .control),
            HotkeyBinding(keyCode: UInt16(kVK_ANSI_4), modifiers: [.command, .shift]),
            HotkeyBinding(keyCode: UInt16(kVK_ANSI_C), modifiers: .command)
        ]
        for combo in reservedCombos {
            if case let .failure(.systemReserved(shortcut, reason)) = HotkeyValidation.validate(combo) {
                XCTAssertFalse(shortcut.isEmpty)
                XCTAssertFalse(reason.isEmpty)
            } else {
                XCTFail("Expected systemReserved error for \(combo.displayString)")
            }
        }

        // Primary vs rewrite conflicts are caught in both directions.
        XCTAssertEqual(
            HotkeyValidation.validate(primary, role: .rewrite, conflictingWith: primary),
            .failure(.conflictsWithPrimary(shortcut: primary.displayString))
        )
        XCTAssertEqual(
            HotkeyValidation.validate(primary, role: .primary, conflictingWith: primary),
            .failure(.conflictsWithRewrite(shortcut: primary.displayString))
        )
    }

    func testCustomPrimaryBindingAndForceQuitEscapeProtection() {
        let customPrimary = HotkeyBinding(keyCode: UInt16(kVK_ANSI_D), modifiers: [.command, .option])
        var machine = HotkeyStateMachine(
            trigger: customPrimary.trigger,
            triggerMode: .hold,
            isDictationActive: true
        )
        let t0 = ContinuousClock.now

        let press = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: customPrimary.keyCode,
            modifiers: customPrimary.modifiers,
            receivedAt: t0
        ))
        XCTAssertTrue(press.shouldSwallow)
        XCTAssertEqual(press.events, [.pressed(trigger: customPrimary.trigger, receivedAt: t0)])

        // Even when primary uses ⌘⌥, macOS Force Quit (⌘⌥Esc) must pass through untouched.
        let forceQuit = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [.command, .option],
            receivedAt: t0 + .milliseconds(20)
        ))
        XCTAssertFalse(forceQuit.shouldSwallow)
        XCTAssertTrue(forceQuit.events.isEmpty)

        // Plain Esc still cancels dictation and swallows cleanly.
        let cancelEsc = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0 + .milliseconds(30)
        ))
        XCTAssertTrue(cancelEsc.shouldSwallow)
        XCTAssertEqual(cancelEsc.events, [.cancelledByEscape(receivedAt: t0 + .milliseconds(30))])
    }

    func testBareFunctionKeyPrimaryBindingWorksInHoldMode() {
        let f18 = HotkeyBinding(keyCode: UInt16(kVK_F18), modifiers: [])
        var machine = HotkeyStateMachine(trigger: f18.trigger, triggerMode: .hold)
        let t0 = ContinuousClock.now

        let press = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_F18),
            modifiers: [],
            receivedAt: t0
        ))
        XCTAssertTrue(press.shouldSwallow)
        XCTAssertEqual(press.events, [.pressed(trigger: f18.trigger, receivedAt: t0)])

        let release = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_F18),
            modifiers: [],
            receivedAt: t0 + .milliseconds(100)
        ))
        XCTAssertTrue(release.shouldSwallow)
        XCTAssertEqual(release.events, [.released(trigger: f18.trigger, reason: .normal, receivedAt: t0 + .milliseconds(100))])
    }

    func testRewriteShortcutTriggersSwallowsAndHandlesEarlyModifierRelease() {
        let rewrite = HotkeyBinding(keyCode: UInt16(kVK_ANSI_R), modifiers: [.option, .shift])
        var machine = HotkeyStateMachine(
            trigger: .optionSpace,
            triggerMode: .toggle,
            rewriteBinding: rewrite
        )
        let t0 = ContinuousClock.now

        let down = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: rewrite.keyCode,
            modifiers: rewrite.modifiers,
            receivedAt: t0
        ))
        XCTAssertTrue(down.shouldSwallow)
        XCTAssertTrue(down.didTriggerRewrite)
        XCTAssertTrue(down.events.isEmpty)

        // Autorepeat is swallowed without firing again.
        let repeatEvt = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: rewrite.keyCode,
            modifiers: rewrite.modifiers,
            isAutorepeat: true,
            receivedAt: t0 + .milliseconds(40)
        ))
        XCTAssertTrue(repeatEvt.shouldSwallow)
        XCTAssertFalse(repeatEvt.didTriggerRewrite)

        // Early modifier lift followed by lingering keyUp still swallows keyUp.
        let modUp = machine.process(HotkeyRawEvent(
            kind: .flagsChanged,
            keyCode: UInt16(kVK_Option),
            modifiers: .shift,
            receivedAt: t0 + .milliseconds(70)
        ))
        XCTAssertFalse(modUp.shouldSwallow)

        let lingeringUp = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: rewrite.keyCode,
            modifiers: .shift,
            receivedAt: t0 + .milliseconds(90)
        ))
        XCTAssertTrue(lingeringUp.shouldSwallow)
        XCTAssertFalse(lingeringUp.didTriggerRewrite)
    }

    func testHotkeyServiceUpdatesPersistsAndFiresRewriteCallback() async throws {
        let suiteName = "com.hyder.Hush.tests.hotkey.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?
        var rewriteFiredCount = 0

        let service = HotkeyService(
            permissionsService: permissions,
            userDefaults: defaults,
            observeSystemNotifications: false,
            watchdogInterval: .seconds(10),
            systemInputProbe: { _ in
                HotkeySystemInputSnapshot(isSecureInputEnabled: false, activeModifiers: [], isTriggerKeyDown: false)
            },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.onRewriteShortcut = {
            rewriteFiredCount += 1
        }
        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend")
        }

        let newPrimary = HotkeyBinding(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .option])
        let rewrite = HotkeyBinding(keyCode: UInt16(kVK_ANSI_R), modifiers: [.option, .shift])

        XCTAssertEqual(service.updateBinding(newPrimary), .success(newPrimary))
        XCTAssertEqual(service.binding, newPrimary)
        XCTAssertEqual(service.updateRewriteBinding(rewrite), .success(rewrite))
        XCTAssertEqual(service.rewriteBinding, rewrite)

        // Setting rewrite to match primary must fail without overwriting.
        XCTAssertEqual(
            service.updateRewriteBinding(newPrimary),
            .failure(.conflictsWithPrimary(shortcut: newPrimary.displayString))
        )
        XCTAssertEqual(service.rewriteBinding, rewrite)

        // Verify persistence helpers.
        XCTAssertEqual(HotkeyService.loadPrimaryBinding(from: defaults), newPrimary)
        XCTAssertEqual(HotkeyService.loadRewriteBinding(from: defaults), rewrite)

        // Trigger the rewrite shortcut through the live backend signal stream.
        backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: rewrite.keyCode,
            modifiers: rewrite.modifiers
        ))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(rewriteFiredCount, 1)

        // Clearing rewrite removes it from state and persistence.
        service.clearRewriteBinding()
        XCTAssertNil(service.rewriteBinding)
        XCTAssertNil(HotkeyService.loadRewriteBinding(from: defaults))

        service.stopAndCleanUp()
    }

    // MARK: - Spotlight / Escape Passthrough & Manual Keyboard Edit Tests

    func testEscapePassthroughWhenShouldCaptureEscapeReturnsFalse() {
        var machine = HotkeyStateMachine(
            trigger: .optionSpace,
            triggerMode: .toggle,
            isDictationActive: true,
            shouldCaptureEscape: { false }
        )
        let t0 = ContinuousClock.now

        let escDown = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0
        ))
        XCTAssertFalse(escDown.shouldSwallow)
        XCTAssertTrue(escDown.events.isEmpty)
        XCTAssertFalse(escDown.didDetectManualEdit)
        XCTAssertTrue(machine.isDictationActive)

        // Matching Esc keyUp must also pass through unswallowed.
        let escUp = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0 + .milliseconds(25)
        ))
        XCTAssertFalse(escUp.shouldSwallow)
        XCTAssertTrue(escUp.events.isEmpty)
        XCTAssertTrue(machine.isDictationActive)

        // Autorepeated Esc while overlay/other app owns focus must also pass through.
        let escRepeat = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            isAutorepeat: true,
            receivedAt: t0 + .milliseconds(80)
        ))
        XCTAssertFalse(escRepeat.shouldSwallow)
        XCTAssertTrue(escRepeat.events.isEmpty)
        XCTAssertFalse(escRepeat.didDetectManualEdit)
        XCTAssertTrue(machine.isDictationActive)
    }

    func testEscapeStillSwallowsAndCancelsWhenShouldCaptureEscapeReturnsTrue() {
        var machine = HotkeyStateMachine(
            trigger: .optionSpace,
            triggerMode: .toggle,
            isDictationActive: true,
            shouldCaptureEscape: { true }
        )
        let t0 = ContinuousClock.now

        let escDown = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0
        ))
        XCTAssertTrue(escDown.shouldSwallow)
        XCTAssertEqual(escDown.events, [.cancelledByEscape(receivedAt: t0)])
        XCTAssertFalse(escDown.didDetectManualEdit)

        let escUp = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0 + .milliseconds(20)
        ))
        XCTAssertTrue(escUp.shouldSwallow)
        XCTAssertTrue(escUp.events.isEmpty)
    }

    func testManualKeyboardEditDetectionPassesEventsThroughWithoutSwallowing() {
        let rewrite = HotkeyBinding(keyCode: UInt16(kVK_ANSI_R), modifiers: [.option, .shift])
        var machine = HotkeyStateMachine(
            trigger: .optionSpace,
            triggerMode: .toggle,
            rewriteBinding: rewrite,
            isDictationActive: true
        )
        let t0 = ContinuousClock.now

        let editEvents: [(UInt16, HotkeyModifiers, String)] = [
            (UInt16(kVK_Delete), [], "Backspace"),
            (UInt16(kVK_ForwardDelete), [], "ForwardDelete"),
            (UInt16(kVK_Return), [], "Return"),
            (UInt16(kVK_ANSI_KeypadEnter), [], "KeypadEnter"),
            (UInt16(kVK_Tab), [], "Tab"),
            (UInt16(kVK_LeftArrow), [], "LeftArrow"),
            (UInt16(kVK_RightArrow), [], "RightArrow"),
            (UInt16(kVK_UpArrow), [], "UpArrow"),
            (UInt16(kVK_DownArrow), [], "DownArrow"),
            (UInt16(kVK_Home), [], "Home"),
            (UInt16(kVK_End), [], "End"),
            (UInt16(kVK_ANSI_A), [], "typing 'a'"),
            (UInt16(kVK_Space), [], "typing Space"),
            (UInt16(kVK_ANSI_Z), .command, "Cmd+Z"),
            (UInt16(kVK_ANSI_X), .command, "Cmd+X"),
            (UInt16(kVK_ANSI_V), .command, "Cmd+V"),
            (UInt16(kVK_ANSI_A), .command, "Cmd+A"),
            (UInt16(kVK_Delete), .command, "Cmd+Delete")
        ]

        for (index, (keyCode, modifiers, label)) in editEvents.enumerated() {
            let output = machine.process(HotkeyRawEvent(
                kind: .keyDown,
                keyCode: keyCode,
                modifiers: modifiers,
                receivedAt: t0 + .milliseconds(index * 10)
            ))
            XCTAssertFalse(output.shouldSwallow, "\(label) must pass through unswallowed")
            XCTAssertTrue(output.didDetectManualEdit, "\(label) must trigger manualKeyboardEdit")
            XCTAssertTrue(output.events.isEmpty, "\(label) must not emit hotkey events")
        }

        // Non-edit shortcuts must not trigger manualKeyboardEdit.
        let nonEditEvents: [(UInt16, HotkeyModifiers, String)] = [
            (UInt16(kVK_ANSI_C), .command, "Cmd+C"),
            (UInt16(kVK_Space), .command, "Cmd+Space"),
            (UInt16(kVK_Tab), .command, "Cmd+Tab"),
            (UInt16(kVK_LeftArrow), .control, "Ctrl+LeftArrow"),
            (UInt16(kVK_ANSI_A), .control, "Ctrl+A"),
            (UInt16(kVK_F18), [], "F18")
        ]

        for (index, (keyCode, modifiers, label)) in nonEditEvents.enumerated() {
            let output = machine.process(HotkeyRawEvent(
                kind: .keyDown,
                keyCode: keyCode,
                modifiers: modifiers,
                receivedAt: t0 + .milliseconds(500 + index * 10)
            ))
            XCTAssertFalse(output.shouldSwallow, "\(label) must pass through unswallowed")
            XCTAssertFalse(output.didDetectManualEdit, "\(label) must not trigger manualKeyboardEdit")
        }
    }

    func testSyntheticPrimaryRewriteAndEscapeEventsDoNotTriggerManualKeyboardEdit() {
        let rewrite = HotkeyBinding(keyCode: UInt16(kVK_ANSI_R), modifiers: [.option, .shift])
        var machine = HotkeyStateMachine(
            trigger: .optionSpace,
            triggerMode: .toggle,
            rewriteBinding: rewrite,
            isDictationActive: true,
            shouldCaptureEscape: { false }
        )
        let t0 = ContinuousClock.now

        // Hush-tagged synthetic Backspace and typing events must never trigger manualKeyboardEdit.
        let syntheticBackspace = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Delete),
            modifiers: [],
            userData: HotkeyStateMachine.syntheticEventUserData,
            receivedAt: t0
        ))
        XCTAssertFalse(syntheticBackspace.shouldSwallow)
        XCTAssertFalse(syntheticBackspace.didDetectManualEdit)

        let syntheticTyping = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_ANSI_H),
            modifiers: [],
            userData: HotkeyStateMachine.syntheticEventUserData,
            receivedAt: t0 + .milliseconds(5)
        ))
        XCTAssertFalse(syntheticTyping.shouldSwallow)
        XCTAssertFalse(syntheticTyping.didDetectManualEdit)

        // Primary hotkey does not trigger manualKeyboardEdit.
        let primaryPress = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0 + .milliseconds(10)
        ))
        XCTAssertTrue(primaryPress.shouldSwallow)
        XCTAssertFalse(primaryPress.didDetectManualEdit)

        // Release primary key cleanly before testing rewrite.
        _ = machine.process(HotkeyRawEvent(
            kind: .keyUp,
            keyCode: UInt16(kVK_Space),
            modifiers: .option,
            receivedAt: t0 + .milliseconds(20)
        ))

        // Rewrite hotkey does not trigger manualKeyboardEdit.
        let rewritePress = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: rewrite.keyCode,
            modifiers: rewrite.modifiers,
            receivedAt: t0 + .milliseconds(30)
        ))
        XCTAssertTrue(rewritePress.shouldSwallow)
        XCTAssertTrue(rewritePress.didTriggerRewrite)
        XCTAssertFalse(rewritePress.didDetectManualEdit)

        // Esc (even when passed through) does not trigger manualKeyboardEdit.
        let escapePass = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0 + .milliseconds(40)
        ))
        XCTAssertFalse(escapePass.shouldSwallow)
        XCTAssertFalse(escapePass.didDetectManualEdit)

        // When dictation is inactive, normal edits do not trigger manualKeyboardEdit.
        machine.isDictationActive = false
        let inactiveDelete = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Delete),
            modifiers: [],
            receivedAt: t0 + .milliseconds(50)
        ))
        XCTAssertFalse(inactiveDelete.shouldSwallow)
        XCTAssertFalse(inactiveDelete.didDetectManualEdit)

        // When manual edit detection predicate returns false, event still passes through silently.
        machine.isDictationActive = true
        machine.shouldDetectManualEdit = { false }
        let blockedByOverlay = machine.process(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Delete),
            modifiers: [],
            receivedAt: t0 + .milliseconds(60)
        ))
        XCTAssertFalse(blockedByOverlay.shouldSwallow)
        XCTAssertFalse(blockedByOverlay.didDetectManualEdit)
    }

    func testHotkeyServiceForwardsEscapePredicateAndCoalescesManualKeyboardEdits() async {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?
        var manualEditCount = 0

        let service = HotkeyService(
            permissionsService: permissions,
            observeSystemNotifications: false,
            watchdogInterval: .seconds(10),
            systemInputProbe: { _ in
                HotkeySystemInputSnapshot(isSecureInputEnabled: false, activeModifiers: [], isTriggerKeyDown: false)
            },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        service.onManualKeyboardEdit = {
            manualEditCount += 1
        }
        service.shouldCaptureEscape = { false }
        service.activeTargetPID = 12345
        service.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend")
        }

        service.isDictationActive = true

        // Local and global Esc both respect shouldCaptureEscape == false.
        let t0 = ContinuousClock.now
        XCTAssertFalse(service.processLocalEscapeKeyDown(
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            isAutorepeat: false,
            isAppActive: true,
            receivedAt: t0
        ))
        let globalEsc = backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0 + .milliseconds(10)
        ))
        XCTAssertFalse(globalEsc.shouldSwallow)
        XCTAssertTrue(globalEsc.events.isEmpty)
        XCTAssertTrue(service.isDictationActive)

        // Rapid manual edit burst coalesces cleanly onto MainActor.
        let delOut = backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Delete),
            modifiers: [],
            receivedAt: t0 + .milliseconds(20)
        ))
        let typeOut = backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_ANSI_A),
            modifiers: [],
            receivedAt: t0 + .milliseconds(25)
        ))
        XCTAssertFalse(delOut.shouldSwallow)
        XCTAssertTrue(delOut.didDetectManualEdit)
        XCTAssertFalse(typeOut.shouldSwallow)
        XCTAssertTrue(typeOut.didDetectManualEdit)

        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertGreaterThanOrEqual(manualEditCount, 1)
        XCTAssertLessThanOrEqual(manualEditCount, 2)

        // Switching shouldCaptureEscape back to true restores Esc capture.
        service.shouldCaptureEscape = { true }
        let capturedEsc = backend.simulateRawEvent(HotkeyRawEvent(
            kind: .keyDown,
            keyCode: UInt16(kVK_Escape),
            modifiers: [],
            receivedAt: t0 + .milliseconds(100)
        ))
        XCTAssertTrue(capturedEsc.shouldSwallow)
        XCTAssertEqual(capturedEsc.events, [.cancelledByEscape(receivedAt: t0 + .milliseconds(100))])

        service.stopAndCleanUp()
    }

    // MARK: - LoginItemService Tests

    func testLoginItemServiceLifecycleAndFirstLaunchPromptState() throws {
        let suiteName = "com.hyder.Hush.tests.login.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        final class MockLoginBackend: LoginItemBackend, @unchecked Sendable {
            private let lock = NSLock()
            var status: LoginItemStatus = .notRegistered
            var registerCalls = 0
            var unregisterCalls = 0
            var settingsOpenCalls = 0
            var errorToThrow: Error?

            func currentStatus() -> LoginItemStatus {
                lock.withLock { status }
            }

            func register() throws {
                try lock.withLock {
                    registerCalls += 1
                    if let errorToThrow { throw errorToThrow }
                    status = .enabled
                }
            }

            func unregister() throws {
                try lock.withLock {
                    unregisterCalls += 1
                    if let errorToThrow { throw errorToThrow }
                    status = .notRegistered
                }
            }

            func openSystemSettings() {
                lock.withLock { settingsOpenCalls += 1 }
            }
        }

        let backend = MockLoginBackend()

        // Suppressed under XCTest by default.
        let testModeService = LoginItemService(backend: backend, userDefaults: defaults)
        XCTAssertFalse(testModeService.shouldPromptOnFirstLaunch)

        // Outside test mode, prompts once until marked prompted or already enabled.
        let service = LoginItemService(backend: backend, userDefaults: defaults, isRunningUnderTests: false)
        XCTAssertTrue(service.shouldPromptOnFirstLaunch)
        XCTAssertFalse(service.isEnabled)
        XCTAssertFalse(service.needsApproval)

        service.markPrompted()
        XCTAssertFalse(service.shouldPromptOnFirstLaunch)

        try service.setEnabled(true)
        XCTAssertTrue(service.isEnabled)
        XCTAssertEqual(backend.registerCalls, 1)

        // Pending approval state surfaces cleanly.
        backend.status = .requiresApproval
        service.refresh()
        XCTAssertTrue(service.needsApproval)
        XCTAssertFalse(service.isEnabled)

        service.openLoginItemsSettings()
        XCTAssertEqual(backend.settingsOpenCalls, 1)

        try service.setEnabled(false)
        XCTAssertFalse(service.isEnabled)
        XCTAssertEqual(backend.unregisterCalls, 1)

        // Registration errors are wrapped into LoginItemServiceError.
        backend.errorToThrow = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "blocked"])
        XCTAssertThrowsError(try service.setEnabled(true)) { error in
            guard case .registrationFailed = error as? LoginItemServiceError else {
                return XCTFail("Expected registrationFailed, got \(error)")
            }
        }
    }

    // MARK: - MediaPlaybackService Tests

    func testMediaPlaybackServicePausesOnlyPlayingAndResumesOnlyWhatItPaused() async {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            var executedScripts: [String] = []

            func record(_ script: String) {
                lock.withLock { executedScripts.append(script) }
            }

            var count: Int {
                lock.withLock { executedScripts.count }
            }
        }

        let recorder = Recorder()
        let service = MediaPlaybackService(
            isEnabled: true,
            userDefaults: nil,
            runningAppsProvider: { [.spotify, .music] },
            scriptExecutor: { script, _ in
                recorder.record(script)
                if script.contains("com.spotify.client") && script.contains("return \"paused\"") {
                    return .output("paused\n")
                }
                if script.contains("com.apple.Music") && script.contains("return \"paused\"") {
                    return .output("idle\n")
                }
                return .output("resumed\n")
            }
        )

        await service.pauseIfPlaying()
        XCTAssertEqual(service.pausedApps, [.spotify])
        XCTAssertEqual(recorder.count, 2)

        await service.resumeIfPaused()
        XCTAssertTrue(service.pausedApps.isEmpty)
        XCTAssertEqual(recorder.count, 3)
        XCTAssertTrue(recorder.executedScripts[2].contains("com.spotify.client"))
    }

    func testMediaPlaybackServiceSkipsDisabledNoRunningAppsAndCachesJSDisabledBrowser() async {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            var executedScripts: [String] = []

            func record(_ script: String) {
                lock.withLock { executedScripts.append(script) }
            }

            var count: Int {
                lock.withLock { executedScripts.count }
            }
        }

        let recorder = Recorder()
        let noAppsService = MediaPlaybackService(
            isEnabled: true,
            userDefaults: nil,
            runningAppsProvider: { [] },
            scriptExecutor: { script, _ in
                recorder.record(script)
                return .output("paused")
            }
        )
        await noAppsService.pauseIfPlaying()
        XCTAssertEqual(recorder.count, 0)

        let browserRecorder = Recorder()
        let browserService = MediaPlaybackService(
            isEnabled: true,
            userDefaults: nil,
            runningAppsProvider: { [.chrome] },
            scriptExecutor: { script, _ in
                browserRecorder.record(script)
                return .failed("Executing JavaScript through AppleScript is turned off.")
            }
        )
        await browserService.pauseIfPlaying()
        XCTAssertEqual(browserRecorder.count, 1)
        XCTAssertTrue(browserService.pausedApps.isEmpty)

        // Cached as unavailable so subsequent dictations don't re-run osascript.
        await browserService.pauseIfPlaying()
        XCTAssertEqual(browserRecorder.count, 1)

        // Clearing the cache allows retrying after the user enables the browser setting.
        browserService.resetBrowserAvailabilityCache()
        await browserService.pauseIfPlaying()
        XCTAssertEqual(browserRecorder.count, 2)

        // Disabled service does nothing.
        browserService.isEnabled = false
        browserService.resetBrowserAvailabilityCache()
        await browserService.pauseIfPlaying()
        XCTAssertEqual(browserRecorder.count, 2)
    }

    func testMediaPlaybackScriptBuildersAreWellFormed() {
        for app in MediaPlaybackApp.allCases {
            let pause = MediaPlaybackService.pauseScript(for: app)
            let resume = MediaPlaybackService.resumeScript(for: app)
            XCTAssertTrue(pause.contains(app.bundleIdentifier))
            XCTAssertTrue(resume.contains(app.bundleIdentifier))
            XCTAssertFalse(pause.isEmpty)
            XCTAssertFalse(resume.isEmpty)
        }
    }

    // MARK: - Live-Typing Return Blocking Tests

    func testBlockReturnWhileLiveTypingDispatchesDynamicallyThroughProtocols() {
        let permissions = MockPermissionsProvider(isAccessibilityTrusted: true)
        var createdBackend: MockHotkeyTapBackend?

        let service = HotkeyService(
            permissionsService: permissions,
            observeSystemNotifications: false,
            watchdogInterval: .seconds(10),
            systemInputProbe: { _ in
                HotkeySystemInputSnapshot(isSecureInputEnabled: false, activeModifiers: [], isTriggerKeyDown: false)
            },
            backendFactory: { mode, trigger, triggerMode, isDictationActive, continuation in
                let backend = MockHotkeyTapBackend(
                    mode: mode,
                    trigger: trigger,
                    triggerMode: triggerMode,
                    isDictationActive: isDictationActive,
                    signalContinuation: continuation
                )
                createdBackend = backend
                return backend
            }
        )

        let controlling: any HotkeyControlling = service
        controlling.startIfAuthorized(allowListenOnlyFallback: false)
        guard let backend = createdBackend else {
            return XCTFail("Expected mock backend")
        }

        // Dynamic dispatch through `any HotkeyControlling` -> `any HotkeyTapBackend`.
        controlling.blockReturnWhileLiveTyping = true
        XCTAssertTrue(controlling.blockReturnWhileLiveTyping)
        XCTAssertEqual(backend.blockReturnHistory.last, true)

        controlling.blockReturnWhileLiveTyping = false
        XCTAssertFalse(controlling.blockReturnWhileLiveTyping)
        XCTAssertEqual(backend.blockReturnHistory.last, false)

        controlling.stopAndCleanUp()
    }

    func testShouldSwallowLiveTypingReturnEnforcesAllSafetyGates() {
        // Allowed only when activeFilter, enabled, dictation active, unmodified, no launcher, matching PID.
        XCTAssertTrue(HotkeyService.shouldSwallowLiveTypingReturn(
            mode: .activeFilter,
            blockReturnWhileLiveTyping: true,
            isDictationActive: true,
            modifiers: [],
            targetPID: 1234,
            frontmostPID: 1234,
            launcherOverlayVisible: false
        ))

        // Must NOT swallow outside active dictation.
        XCTAssertFalse(HotkeyService.shouldSwallowLiveTypingReturn(
            mode: .activeFilter,
            blockReturnWhileLiveTyping: true,
            isDictationActive: false,
            modifiers: [],
            targetPID: 1234,
            frontmostPID: 1234,
            launcherOverlayVisible: false
        ))

        // Must NOT swallow when disabled or in listenOnly mode.
        XCTAssertFalse(HotkeyService.shouldSwallowLiveTypingReturn(
            mode: .activeFilter,
            blockReturnWhileLiveTyping: false,
            isDictationActive: true,
            modifiers: [],
            targetPID: 1234,
            frontmostPID: 1234,
            launcherOverlayVisible: false
        ))
        XCTAssertFalse(HotkeyService.shouldSwallowLiveTypingReturn(
            mode: .listenOnly,
            blockReturnWhileLiveTyping: true,
            isDictationActive: true,
            modifiers: [],
            targetPID: 1234,
            frontmostPID: 1234,
            launcherOverlayVisible: false
        ))

        // Must NOT swallow modified Return (Cmd+Return / Shift+Return).
        XCTAssertFalse(HotkeyService.shouldSwallowLiveTypingReturn(
            mode: .activeFilter,
            blockReturnWhileLiveTyping: true,
            isDictationActive: true,
            modifiers: .command,
            targetPID: 1234,
            frontmostPID: 1234,
            launcherOverlayVisible: false
        ))
        XCTAssertFalse(HotkeyService.shouldSwallowLiveTypingReturn(
            mode: .activeFilter,
            blockReturnWhileLiveTyping: true,
            isDictationActive: true,
            modifiers: .shift,
            targetPID: 1234,
            frontmostPID: 1234,
            launcherOverlayVisible: false
        ))

        // Must NOT swallow when launcher overlay is visible or frontmost app changed.
        XCTAssertFalse(HotkeyService.shouldSwallowLiveTypingReturn(
            mode: .activeFilter,
            blockReturnWhileLiveTyping: true,
            isDictationActive: true,
            modifiers: [],
            targetPID: 1234,
            frontmostPID: 1234,
            launcherOverlayVisible: true
        ))
        XCTAssertFalse(HotkeyService.shouldSwallowLiveTypingReturn(
            mode: .activeFilter,
            blockReturnWhileLiveTyping: true,
            isDictationActive: true,
            modifiers: [],
            targetPID: 1234,
            frontmostPID: 5678,
            launcherOverlayVisible: false
        ))
    }
}

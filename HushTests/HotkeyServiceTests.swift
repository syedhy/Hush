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

    func setTapEnabled(_ enabled: Bool) {
        lock.withLock { _isTapEnabled = enabled }
    }

    func updateTrigger(_ trigger: HotkeyTrigger) -> HotkeyEvent? {
        lock.withLock {
            machine.updateTrigger(trigger, at: .now)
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
}

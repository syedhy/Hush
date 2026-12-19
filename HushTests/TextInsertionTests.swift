import AppKit
import ApplicationServices
import XCTest
@testable import Hush

private final class MockAXElement: AXElementHandle, @unchecked Sendable {
    private let lock = NSLock()
    let id: String
    var pid: pid_t
    var role: String?
    var subrole: String?
    var isSecure: Bool
    var isNonEditable: Bool
    var isSelectedTextSettable: Bool
    var isValueSettable: Bool
    var isValueReadable: Bool
    var isSelectedTextRangeSettable: Bool
    var text: String
    var selectedRange: UTF16TextRange?
    var isInvalidated: Bool = false

    var setSelectedRangeError: AXError = .success
    var setSelectedTextError: AXError = .success
    var setValueError: AXError = .success
    var copyValueError: AXError = .success
    var inspectError: AXError = .success
    var silentNoOpSelectedText: Bool = false
    var silentNoOpValue: Bool = false

    private(set) var setSelectedRangeCalls: [UTF16TextRange] = []
    private(set) var setSelectedTextCalls: [String] = []
    private(set) var setValueCalls: [String] = []

    init(
        id: String = UUID().uuidString,
        pid: pid_t = 1234,
        role: String? = kAXTextAreaRole as String,
        subrole: String? = nil,
        isSecure: Bool = false,
        isNonEditable: Bool = false,
        isSelectedTextSettable: Bool = true,
        isValueSettable: Bool = true,
        isValueReadable: Bool = true,
        isSelectedTextRangeSettable: Bool = true,
        text: String = "",
        selectedRange: UTF16TextRange? = UTF16TextRange(location: 0, length: 0)
    ) {
        self.id = id
        self.pid = pid
        self.role = role
        self.subrole = subrole
        self.isSecure = isSecure
        self.isNonEditable = isNonEditable
        self.isSelectedTextSettable = isSelectedTextSettable
        self.isValueSettable = isValueSettable
        self.isValueReadable = isValueReadable
        self.isSelectedTextRangeSettable = isSelectedTextRangeSettable
        self.text = text
        self.selectedRange = selectedRange
    }

    func snapshot<T>(_ body: (MockAXElement) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    func recordSetSelectedRange(_ range: UTF16TextRange) -> AXError {
        lock.lock()
        defer { lock.unlock() }
        if isInvalidated { return .invalidUIElement }
        setSelectedRangeCalls.append(range)
        guard setSelectedRangeError == .success else { return setSelectedRangeError }
        let total = text.utf16.count
        let clampedLoc = min(max(0, range.location), total)
        let clampedLen = min(max(0, range.length), total - clampedLoc)
        selectedRange = UTF16TextRange(location: clampedLoc, length: clampedLen)
        return .success
    }

    func recordSetSelectedText(_ replacement: String) -> AXError {
        lock.lock()
        defer { lock.unlock() }
        if isInvalidated { return .invalidUIElement }
        setSelectedTextCalls.append(replacement)
        guard setSelectedTextError == .success else { return setSelectedTextError }
        if silentNoOpSelectedText {
            return .success
        }
        let range = selectedRange ?? UTF16TextRange(location: text.utf16.count, length: 0)
        let (updated, applied) = TextInsertionService.replacingUTF16Range(
            in: text,
            range: range,
            with: replacement
        )
        text = updated
        selectedRange = UTF16TextRange(location: applied.location + replacement.utf16.count, length: 0)
        return .success
    }

    func recordSetValue(_ newValue: String) -> AXError {
        lock.lock()
        defer { lock.unlock() }
        if isInvalidated { return .invalidUIElement }
        setValueCalls.append(newValue)
        guard setValueError == .success else { return setValueError }
        if silentNoOpValue {
            return .success
        }
        text = newValue
        return .success
    }
}

private final class MockAXTextDriver: AXTextDriving, @unchecked Sendable {
    private let lock = NSLock()
    var focusedElement: MockAXElement?
    var appFocusedElements: [pid_t: MockAXElement] = [:]
    var copyFocusedError: AXError = .noValue

    private(set) var copyFocusedCallCount: Int = 0
    private(set) var copyAppFocusedCalls: [pid_t] = []

    init(focusedElement: MockAXElement? = nil) {
        self.focusedElement = focusedElement
    }

    func withLock<T>(_ body: (MockAXTextDriver) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    func copyFocusedElement() -> AXDriverResult<any AXElementHandle> {
        lock.lock()
        defer { lock.unlock() }
        copyFocusedCallCount += 1
        if let focusedElement {
            return .success(focusedElement)
        }
        return .failure(copyFocusedError)
    }

    func copyFocusedElement(forProcessIdentifier pid: pid_t) -> AXDriverResult<any AXElementHandle> {
        lock.lock()
        defer { lock.unlock() }
        copyAppFocusedCalls.append(pid)
        if let element = appFocusedElements[pid] {
            return .success(element)
        }
        if let focusedElement, focusedElement.pid == pid {
            return .success(focusedElement)
        }
        return .failure(copyFocusedError)
    }

    func copyPID(of handle: any AXElementHandle) -> pid_t? {
        guard let element = handle as? MockAXElement else { return nil }
        return element.snapshot { $0.pid }
    }

    func inspectElement(_ handle: any AXElementHandle, includeValue: Bool) -> AXDriverResult<AXElementInspection> {
        guard let element = handle as? MockAXElement else { return .failure(.invalidUIElement) }
        return element.snapshot { el in
            if el.isInvalidated {
                return .failure(.invalidUIElement)
            }
            if el.inspectError != .success {
                return .failure(el.inspectError)
            }
            let inspection = AXElementInspection(
                role: el.role,
                subrole: el.subrole,
                isSecure: el.isSecure,
                isNonEditable: el.isNonEditable,
                isSelectedTextSettable: el.isSelectedTextSettable,
                isValueSettable: el.isValueSettable,
                isValueReadable: el.isValueReadable,
                isSelectedTextRangeSettable: el.isSelectedTextRangeSettable,
                selectedRange: el.selectedRange,
                currentValueLength: el.isValueReadable ? el.text.utf16.count : nil,
                value: includeValue && el.isValueReadable ? el.text : nil
            )
            return .success(inspection)
        }
    }

    func copyValue(of handle: any AXElementHandle) -> AXDriverResult<String> {
        guard let element = handle as? MockAXElement else { return .failure(.invalidUIElement) }
        return element.snapshot { el in
            if el.isInvalidated { return .failure(.invalidUIElement) }
            if el.copyValueError != .success { return .failure(el.copyValueError) }
            guard el.isValueReadable else { return .failure(.noValue) }
            return .success(el.text)
        }
    }

    func copySelectedRange(of handle: any AXElementHandle) -> AXDriverResult<UTF16TextRange> {
        guard let element = handle as? MockAXElement else { return .failure(.invalidUIElement) }
        return element.snapshot { el in
            if el.isInvalidated { return .failure(.invalidUIElement) }
            guard let range = el.selectedRange else { return .failure(.noValue) }
            return .success(range)
        }
    }

    func setSelectedRange(_ range: UTF16TextRange, on handle: any AXElementHandle) -> AXError {
        guard let element = handle as? MockAXElement else { return .invalidUIElement }
        return element.recordSetSelectedRange(range)
    }

    func setSelectedText(_ text: String, on handle: any AXElementHandle) -> AXError {
        guard let element = handle as? MockAXElement else { return .invalidUIElement }
        return element.recordSetSelectedText(text)
    }

    func setValue(_ value: String, on handle: any AXElementHandle) -> AXError {
        guard let element = handle as? MockAXElement else { return .invalidUIElement }
        return element.recordSetValue(value)
    }
}

@MainActor
private final class MockEnvironmentChecker: TextInsertionEnvironmentChecking {
    var accessibilityTrusted = true
    var postEventAuthorized = true
    var secureEventInputEnabled = false
    var focusedElementResult: FocusedElementCheckResult = .editableOrAllowed

    var inspectDelay: Duration = .zero
    private(set) var inspectCallCount = 0

    func isAccessibilityTrusted() -> Bool {
        accessibilityTrusted
    }

    func isPostEventAuthorized() -> Bool {
        postEventAuthorized
    }

    func isSecureEventInputEnabled() -> Bool {
        secureEventInputEnabled
    }

    func inspectFocusedElement() async -> FocusedElementCheckResult {
        inspectCallCount += 1
        if inspectDelay > .zero {
            try? await Task.sleep(for: inspectDelay)
        }
        return focusedElementResult
    }
}

@MainActor
private final class MockFrontmostAppProvider: FrontmostApplicationProviding {
    var currentApp: TargetAppSnapshot? = TargetAppSnapshot(
        processIdentifier: 1234,
        bundleIdentifier: "com.apple.TextEdit",
        localizedName: "TextEdit"
    )

    func frontmostApplication() -> TargetAppSnapshot? {
        currentApp
    }
}

@MainActor
private final class MockKeyCodeResolver: PasteKeyCodeResolving {
    var keyCode: CGKeyCode = 9

    func resolvePasteVirtualKeyCode() -> CGKeyCode {
        keyCode
    }
}

private final class MockMenuPasteActionPerformer: MenuPasteActionPerforming, @unchecked Sendable {
    private let lock = NSLock()
    var canPerform: Bool
    var shouldSucceed: Bool
    var onPerform: ((pid_t) -> Void)?
    private(set) var canPerformCalls: [pid_t] = []
    private(set) var performedPIDs: [pid_t] = []

    init(canPerform: Bool = false, shouldSucceed: Bool = false) {
        self.canPerform = canPerform
        self.shouldSucceed = shouldSucceed
    }

    func snapshot<T>(_ body: (MockMenuPasteActionPerformer) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    func canPerformPaste(forProcessIdentifier pid: pid_t) -> Bool {
        lock.lock()
        canPerformCalls.append(pid)
        let result = canPerform
        lock.unlock()
        return result
    }

    func performPaste(forProcessIdentifier pid: pid_t) -> Bool {
        lock.lock()
        performedPIDs.append(pid)
        let result = shouldSucceed
        let callback = onPerform
        lock.unlock()
        callback?(pid)
        return result
    }
}

@MainActor
private final class MockPasteEventPoster: PasteEventPosting {
    struct PostedEvent: Equatable {
        let virtualKeyCode: CGKeyCode
        let userData: Int64
    }

    var shouldSucceed = true
    var onPost: ((PostedEvent) -> Void)?
    private(set) var postedEvents: [PostedEvent] = []

    func postPasteShortcut(virtualKeyCode: CGKeyCode, userData: Int64) -> Bool {
        let event = PostedEvent(virtualKeyCode: virtualKeyCode, userData: userData)
        postedEvents.append(event)
        onPost?(event)
        return shouldSucceed
    }
}

@MainActor
private final class MockLiveDeltaSender: LiveDeltaSending {
    enum DeltaOp: Equatable {
        case backspace(count: Int, userData: Int64)
        case unicode(text: String, userData: Int64)
    }

    var shouldFailBackspace = false
    var shouldFailUnicode = false
    private(set) var ops: [DeltaOp] = []

    func postBackspace(count: Int, userData: Int64) -> Bool {
        ops.append(.backspace(count: count, userData: userData))
        return !shouldFailBackspace
    }

    func postUnicodeString(_ string: String, userData: Int64) -> Bool {
        ops.append(.unicode(text: string, userData: userData))
        return !shouldFailUnicode
    }
}

@MainActor
private final class MockPasteboard: PasteboardAccessing {
    enum WriteKind: Equatable {
        case transient(String)
        case persistent(String)
        case restore(PasteboardSnapshot)
    }

    private(set) var changeCount: Int
    private(set) var items: [PasteboardItemSnapshot]
    private(set) var writeHistory: [WriteKind] = []
    private(set) var capturedSnapshots: [PasteboardSnapshot] = []
    var shouldFailTransientWrite = false
    var shouldFailPersistentWrite = false

    init(initialChangeCount: Int = 1, initialItems: [PasteboardItemSnapshot] = []) {
        self.changeCount = initialChangeCount
        self.items = initialItems
    }

    static func textItems(_ text: String, extraType: NSPasteboard.PasteboardType? = nil, extraData: Data? = nil) -> [PasteboardItemSnapshot] {
        var reps = [
            PasteboardRepresentation(type: .string, data: Data(text.utf8))
        ]
        if let extraType, let extraData {
            reps.append(PasteboardRepresentation(type: extraType, data: extraData))
        }
        return [PasteboardItemSnapshot(representations: reps)]
    }

    var currentString: String? {
        for item in items {
            if let rep = item.representations.first(where: { $0.type == .string }) {
                return String(data: rep.data, encoding: .utf8)
            }
        }
        return nil
    }

    var hasTransientMarkers: Bool {
        let allTypes = Set(items.flatMap { $0.representations.map(\.type) })
        return allTypes.contains(LivePasteboardAdapter.transientType)
            || allTypes.contains(LivePasteboardAdapter.autoGeneratedType)
    }

    func simulateExternalCopy(_ text: String) {
        changeCount += 1
        items = Self.textItems(text)
    }

    func captureSnapshot(maxTotalBytes: Int) -> PasteboardSnapshot {
        var boundedItems: [PasteboardItemSnapshot] = []
        var totalBytes = 0

        for item in items {
            var boundedReps: [PasteboardRepresentation] = []
            for rep in item.representations {
                let (newTotal, overflow) = totalBytes.addingReportingOverflow(rep.data.count)
                guard !overflow, newTotal <= maxTotalBytes else { continue }
                totalBytes = newTotal
                boundedReps.append(rep)
            }
            if !boundedReps.isEmpty {
                boundedItems.append(PasteboardItemSnapshot(representations: boundedReps))
            }
        }

        let snapshot = PasteboardSnapshot(changeCount: changeCount, items: boundedItems)
        capturedSnapshots.append(snapshot)
        return snapshot
    }

    func writeTransientString(_ string: String) -> Bool {
        changeCount += 1
        if shouldFailTransientWrite {
            items = []
            return false
        }

        items = [
            PasteboardItemSnapshot(representations: [
                PasteboardRepresentation(type: .string, data: Data(string.utf8)),
                PasteboardRepresentation(type: LivePasteboardAdapter.transientType, data: Data()),
                PasteboardRepresentation(type: LivePasteboardAdapter.autoGeneratedType, data: Data())
            ])
        ]
        writeHistory.append(.transient(string))
        return true
    }

    func writePersistentString(_ string: String) -> Bool {
        changeCount += 1
        if shouldFailPersistentWrite {
            items = []
            return false
        }

        items = Self.textItems(string)
        writeHistory.append(.persistent(string))
        return true
    }

    @discardableResult
    func restoreSnapshot(_ snapshot: PasteboardSnapshot) -> Bool {
        changeCount += 1
        items = snapshot.items
        writeHistory.append(.restore(snapshot))
        return true
    }
}

@MainActor
final class TextInsertionTests: XCTestCase {
    private let defaultTarget = TargetAppSnapshot(
        processIdentifier: 1234,
        bundleIdentifier: "com.apple.TextEdit",
        localizedName: "TextEdit"
    )

    private func makeSUT(
        environment: MockEnvironmentChecker? = nil,
        frontmost: MockFrontmostAppProvider? = nil,
        pasteboard: MockPasteboard? = nil,
        keyCodeResolver: MockKeyCodeResolver? = nil,
        eventPoster: MockPasteEventPoster? = nil,
        liveDeltaSender: MockLiveDeltaSender? = nil,
        axDriver: MockAXTextDriver? = nil,
        menuPastePerformer: MockMenuPasteActionPerformer? = nil,
        restoreGraceDuration: Duration = .milliseconds(10)
    ) -> (
        service: TextInsertionService,
        environment: MockEnvironmentChecker,
        frontmost: MockFrontmostAppProvider,
        pasteboard: MockPasteboard,
        keyCodeResolver: MockKeyCodeResolver,
        eventPoster: MockPasteEventPoster,
        deltaSender: MockLiveDeltaSender,
        axDriver: MockAXTextDriver,
        menuPastePerformer: MockMenuPasteActionPerformer
    ) {
        let env = environment ?? MockEnvironmentChecker()
        let app = frontmost ?? MockFrontmostAppProvider()
        let pb = pasteboard ?? MockPasteboard()
        let keyResolver = keyCodeResolver ?? MockKeyCodeResolver()
        let poster = eventPoster ?? MockPasteEventPoster()
        let deltaSender = liveDeltaSender ?? MockLiveDeltaSender()
        let driver = axDriver ?? MockAXTextDriver()
        let menuPaste = menuPastePerformer ?? MockMenuPasteActionPerformer(canPerform: false, shouldSucceed: false)

        let service = TextInsertionService(
            environmentChecker: env,
            frontmostAppProvider: app,
            pasteboard: pb,
            keyCodeResolver: keyResolver,
            pasteEventPoster: poster,
            restoreGraceDuration: restoreGraceDuration,
            liveDeltaSender: deltaSender,
            axDriver: driver,
            menuPastePerformer: menuPaste
        )
        return (service, env, app, pb, keyResolver, poster, deltaSender, driver, menuPaste)
    }

    func testCaptureTargetAppReturnsFrontmostSnapshot() {
        let sut = makeSUT()
        XCTAssertEqual(sut.service.captureTargetApp(), defaultTarget)

        sut.frontmost.currentApp = nil
        XCTAssertNil(sut.service.captureTargetApp())
    }

    func testPastedAndGuardedRestorePreservesPriorClipboardItems() async {
        let customType = NSPasteboard.PasteboardType("com.hyder.hush.custom")
        let customData = Data([0x01, 0x02, 0x03])
        let initialItems = MockPasteboard.textItems("original clipboard", extraType: customType, extraData: customData)
        let pasteboard = MockPasteboard(initialChangeCount: 10, initialItems: initialItems)
        let keyResolver = MockKeyCodeResolver()
        keyResolver.keyCode = 47 // e.g., non-ANSI layout 'v'

        var sawTransientMarkersDuringPost = false
        var stringDuringPost: String?
        let poster = MockPasteEventPoster()
        poster.onPost = { _ in
            sawTransientMarkersDuringPost = pasteboard.hasTransientMarkers
            stringDuringPost = pasteboard.currentString
        }

        let sut = makeSUT(
            pasteboard: pasteboard,
            keyCodeResolver: keyResolver,
            eventPoster: poster,
            restoreGraceDuration: .milliseconds(15)
        )

        let outcome = await sut.service.insert("Dictated text.", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertTrue(sawTransientMarkersDuringPost)
        XCTAssertEqual(stringDuringPost, "Dictated text.")
        XCTAssertEqual(
            poster.postedEvents,
            [MockPasteEventPoster.PostedEvent(virtualKeyCode: 47, userData: TextInsertionService.syntheticPasteUserData)]
        )
        XCTAssertEqual(pasteboard.items, initialItems)
        XCTAssertFalse(pasteboard.hasTransientMarkers)
    }

    func testPastedWithEmptyInitialClipboardRestoresToEmpty() async {
        let pasteboard = MockPasteboard(initialChangeCount: 3, initialItems: [])
        let sut = makeSUT(pasteboard: pasteboard, restoreGraceDuration: .milliseconds(10))

        let outcome = await sut.service.insert("Hello", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertTrue(pasteboard.items.isEmpty)
    }

    func testChangeCountMismatchSkipsRestore() async {
        let initialItems = MockPasteboard.textItems("original")
        let pasteboard = MockPasteboard(initialChangeCount: 5, initialItems: initialItems)
        let poster = MockPasteEventPoster()
        poster.onPost = { _ in
            pasteboard.simulateExternalCopy("user copied during paste")
        }

        let sut = makeSUT(
            pasteboard: pasteboard,
            eventPoster: poster,
            restoreGraceDuration: .milliseconds(15)
        )

        let outcome = await sut.service.insert("Dictated text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(pasteboard.currentString, "user copied during paste")
        XCTAssertFalse(pasteboard.writeHistory.contains {
            if case .restore = $0 { return true }
            return false
        })
    }

    func testAccessibilityDeniedCopiesPersistentlyWithoutPaste() async {
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 2, initialItems: MockPasteboard.textItems("old")))
        sut.environment.accessibilityTrusted = false

        let outcome = await sut.service.insert("Fallback text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .copiedToClipboard(.accessibilityDenied))
        XCTAssertEqual(sut.pasteboard.currentString, "Fallback text")
        XCTAssertFalse(sut.pasteboard.hasTransientMarkers)
        XCTAssertEqual(sut.pasteboard.writeHistory, [.persistent("Fallback text")])
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testPostEventDeniedCopiesPersistentlyWithoutPaste() async {
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 2, initialItems: MockPasteboard.textItems("old")))
        sut.environment.accessibilityTrusted = true
        sut.environment.postEventAuthorized = false

        let outcome = await sut.service.insert("Fallback text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .copiedToClipboard(.postEventDenied))
        XCTAssertEqual(sut.pasteboard.currentString, "Fallback text")
        XCTAssertFalse(sut.pasteboard.hasTransientMarkers)
        XCTAssertEqual(sut.pasteboard.writeHistory, [.persistent("Fallback text")])
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testPasteEventFailedCopiesPersistently() async {
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 2, initialItems: MockPasteboard.textItems("old")))
        sut.eventPoster.shouldSucceed = false

        let outcome = await sut.service.insert("Fallback text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .copiedToClipboard(.pasteEventFailed))
        XCTAssertEqual(sut.pasteboard.currentString, "Fallback text")
        XCTAssertFalse(sut.pasteboard.hasTransientMarkers)
        XCTAssertEqual(
            sut.pasteboard.writeHistory,
            [.transient("Fallback text"), .persistent("Fallback text")]
        )
    }

    func testSecurePasswordFieldFailsWithoutTouchingClipboard() async {
        let initialItems = MockPasteboard.textItems("existing clipboard")
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 7, initialItems: initialItems))
        sut.environment.focusedElementResult = .securePasswordField

        let outcome = await sut.service.insert("Dictated text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .failed(.securePasswordField))
        XCTAssertEqual(sut.pasteboard.changeCount, 7)
        XCTAssertEqual(sut.pasteboard.items, initialItems)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testSecureEventInputActiveFailsWithoutTouchingClipboard() async {
        let initialItems = MockPasteboard.textItems("existing clipboard")
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 7, initialItems: initialItems))
        sut.environment.secureEventInputEnabled = true

        let outcome = await sut.service.insert("Dictated text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .failed(.secureEventInputActive))
        XCTAssertEqual(sut.pasteboard.changeCount, 7)
        XCTAssertEqual(sut.pasteboard.items, initialItems)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testFocusChangedFailsWithoutTouchingClipboard() async {
        let initialItems = MockPasteboard.textItems("existing clipboard")
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 9, initialItems: initialItems))
        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 9999,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari"
        )

        let outcome = await sut.service.insert("Dictated text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .failed(.focusChanged))
        XCTAssertEqual(sut.pasteboard.changeCount, 9)
        XCTAssertEqual(sut.pasteboard.items, initialItems)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testNonEditableElementFailsWithoutTouchingClipboard() async {
        let initialItems = MockPasteboard.textItems("existing clipboard")
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 11, initialItems: initialItems))
        sut.environment.focusedElementResult = .nonEditableElement

        let outcome = await sut.service.insert("Dictated text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .failed(.nonEditableElement))
        XCTAssertEqual(sut.pasteboard.changeCount, 11)
        XCTAssertEqual(sut.pasteboard.items, initialItems)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testNoFocusedElementFailsWithoutTouchingClipboard() async {
        let initialItems = MockPasteboard.textItems("existing clipboard")
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 11, initialItems: initialItems))
        sut.environment.focusedElementResult = .noFocusedElement

        let outcome = await sut.service.insert("Dictated text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .failed(.noFocusedElement))
        XCTAssertEqual(sut.pasteboard.changeCount, 11)
        XCTAssertEqual(sut.pasteboard.items, initialItems)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testEmptyTextAndUnavailableTargetFailWithoutTouchingClipboard() async {
        let initialItems = MockPasteboard.textItems("existing clipboard")
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 12, initialItems: initialItems))

        let emptyOutcome = await sut.service.insert("   \n", expectedTarget: defaultTarget)
        XCTAssertEqual(emptyOutcome, .failed(.emptyText))
        XCTAssertEqual(sut.pasteboard.changeCount, 12)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)

        sut.frontmost.currentApp = nil
        let unavailableOutcome = await sut.service.insert("Valid text", expectedTarget: defaultTarget)
        XCTAssertEqual(unavailableOutcome, .failed(.targetAppUnavailable))
        XCTAssertEqual(sut.pasteboard.changeCount, 12)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
    }

    func testClipboardWriteFailedDoesNotFirePasteAndRestoresPriorSnapshot() async {
        let initialItems = MockPasteboard.textItems("keep me")
        let pasteboard = MockPasteboard(initialChangeCount: 4, initialItems: initialItems)
        pasteboard.shouldFailTransientWrite = true
        let sut = makeSUT(pasteboard: pasteboard)

        let outcome = await sut.service.insert("Dictated text", expectedTarget: defaultTarget)

        XCTAssertEqual(outcome, .failed(.clipboardWriteFailed))
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertEqual(pasteboard.items, initialItems)
        XCTAssertEqual(
            pasteboard.writeHistory,
            [.restore(PasteboardSnapshot(changeCount: 4, items: initialItems))]
        )
    }

    func testOverlappingInsertsFlushPendingRestoreBeforeSecondSnapshot() async {
        let initialItems = MockPasteboard.textItems("original")
        let pasteboard = MockPasteboard(initialChangeCount: 1, initialItems: initialItems)
        let sut = makeSUT(pasteboard: pasteboard, restoreGraceDuration: .seconds(5))

        let firstTask = Task { @MainActor in
            await sut.service.insert("first", expectedTarget: defaultTarget)
        }

        while sut.eventPoster.postedEvents.count < 1 {
            await Task.yield()
        }

        XCTAssertEqual(pasteboard.currentString, "first")

        let secondTask = Task { @MainActor in
            await sut.service.insert("second", expectedTarget: defaultTarget)
        }

        while sut.eventPoster.postedEvents.count < 2 {
            await Task.yield()
        }

        // Before the second insert captured its snapshot, the first insert's pending restore
        // was flushed synchronously so the second snapshot saw "original", not "first".
        XCTAssertEqual(pasteboard.capturedSnapshots.count, 2)
        XCTAssertEqual(pasteboard.capturedSnapshots[0].items, initialItems)
        XCTAssertEqual(pasteboard.capturedSnapshots[1].items, initialItems)

        sut.service.stopAndCleanUp()

        let firstOutcome = await firstTask.value
        let secondOutcome = await secondTask.value
        XCTAssertEqual(firstOutcome, .pasted)
        XCTAssertEqual(secondOutcome, .pasted)
        XCTAssertEqual(pasteboard.items, initialItems)
        XCTAssertFalse(pasteboard.hasTransientMarkers)
    }

    func testStopAndCleanUpFlushesPendingRestoreSynchronously() async {
        let initialItems = MockPasteboard.textItems("original")
        let pasteboard = MockPasteboard(initialChangeCount: 1, initialItems: initialItems)
        let sut = makeSUT(pasteboard: pasteboard, restoreGraceDuration: .seconds(5))

        let task = Task { @MainActor in
            await sut.service.insert("transient", expectedTarget: defaultTarget)
        }

        while sut.eventPoster.postedEvents.isEmpty {
            await Task.yield()
        }

        XCTAssertEqual(pasteboard.currentString, "transient")
        XCTAssertTrue(pasteboard.hasTransientMarkers)

        sut.service.stopAndCleanUp()

        XCTAssertEqual(pasteboard.items, initialItems)
        XCTAssertFalse(pasteboard.hasTransientMarkers)

        let outcome = await task.value
        XCTAssertEqual(outcome, .pasted)
    }

    func testLivePasteboardAdapterTransientWriteAndSnapshotRestore() {
        let uniquePasteboard = NSPasteboard.withUniqueName()
        defer { uniquePasteboard.releaseGlobally() }

        uniquePasteboard.clearContents()
        uniquePasteboard.setString("initial text", forType: .string)

        let adapter = LivePasteboardAdapter(pasteboard: uniquePasteboard)
        let snapshot = adapter.captureSnapshot(maxTotalBytes: TextInsertionService.maxSnapshotBytes)

        XCTAssertTrue(adapter.writeTransientString("dictated text"))
        XCTAssertEqual(uniquePasteboard.string(forType: .string), "dictated text")
        XCTAssertNotNil(uniquePasteboard.data(forType: LivePasteboardAdapter.transientType))
        XCTAssertNotNil(uniquePasteboard.data(forType: LivePasteboardAdapter.autoGeneratedType))

        XCTAssertTrue(adapter.restoreSnapshot(snapshot))
        XCTAssertEqual(uniquePasteboard.string(forType: .string), "initial text")
        XCTAssertNil(uniquePasteboard.data(forType: LivePasteboardAdapter.transientType))
    }

    func testAsyncFocusedElementInspectionDoesNotBlockMainActor() async {
        let sut = makeSUT(restoreGraceDuration: .zero)
        sut.environment.inspectDelay = .milliseconds(40)

        var mainActorTicksWhileInspecting = 0
        let insertTask = Task { @MainActor in
            await sut.service.insert("Non-blocking paste", expectedTarget: defaultTarget)
        }

        while sut.environment.inspectCallCount == 0 {
            await Task.yield()
        }

        for _ in 0..<3 {
            mainActorTicksWhileInspecting += 1
            try? await Task.sleep(for: .milliseconds(5))
        }

        let outcome = await insertTask.value
        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(mainActorTicksWhileInspecting, 3)
        XCTAssertEqual(sut.environment.inspectCallCount, 1)
    }

    func testLiveEnvironmentCheckerInspectsFocusedElementAsynchronously() async {
        let checker = LiveTextInsertionEnvironmentChecker()
        let result = await checker.inspectFocusedElement()
        XCTAssertTrue([
            .editableOrAllowed,
            .accessibilityDenied,
            .securePasswordField,
            .noFocusedElement,
            .nonEditableElement
        ].contains(result))
    }

    func testCanTypeLiveAtCursorValidatesPermissionsFocusAndElement() async {
        let sut = makeSUT()
        let initialAllowed = await sut.service.canTypeLiveAtCursor(expectedTarget: defaultTarget)
        XCTAssertTrue(initialAllowed)

        sut.environment.accessibilityTrusted = false
        let axDenied = await sut.service.canTypeLiveAtCursor(expectedTarget: defaultTarget)
        XCTAssertFalse(axDenied)
        sut.environment.accessibilityTrusted = true

        sut.environment.postEventAuthorized = false
        let postDenied = await sut.service.canTypeLiveAtCursor(expectedTarget: defaultTarget)
        XCTAssertFalse(postDenied)
        sut.environment.postEventAuthorized = true

        sut.environment.secureEventInputEnabled = true
        let secureInput = await sut.service.canTypeLiveAtCursor(expectedTarget: defaultTarget)
        XCTAssertFalse(secureInput)
        sut.environment.secureEventInputEnabled = false

        sut.environment.focusedElementResult = .securePasswordField
        let passwordField = await sut.service.canTypeLiveAtCursor(expectedTarget: defaultTarget)
        XCTAssertFalse(passwordField)

        sut.environment.focusedElementResult = .nonEditableElement
        let nonEditable = await sut.service.canTypeLiveAtCursor(expectedTarget: defaultTarget)
        XCTAssertFalse(nonEditable)
        sut.environment.focusedElementResult = .editableOrAllowed

        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 9999,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari"
        )
        let focusChanged = await sut.service.canTypeLiveAtCursor(expectedTarget: defaultTarget)
        XCTAssertFalse(focusChanged)
    }

    func testApplyIncrementalDeltaPostsBackspacesAndChunksUnicodeTo16UTF16Units() async {
        let initialItems = MockPasteboard.textItems("keep clipboard")
        let sut = makeSUT(pasteboard: MockPasteboard(initialChangeCount: 5, initialItems: initialItems))

        let text = "abcdefghijklmnopqrstuvwxyz1234567890" // 36 chars -> chunks of 16, 16, 4
        let applied = await sut.service.applyIncrementalDelta(
            eraseCount: 3,
            insertText: text,
            expectedTarget: defaultTarget
        )

        XCTAssertTrue(applied)
        XCTAssertEqual(sut.deltaSender.ops, [
            .backspace(count: 3, userData: TextInsertionService.syntheticPasteUserData),
            .unicode(text: "abcdefghijklmnop", userData: TextInsertionService.syntheticPasteUserData),
            .unicode(text: "qrstuvwxyz123456", userData: TextInsertionService.syntheticPasteUserData),
            .unicode(text: "7890", userData: TextInsertionService.syntheticPasteUserData)
        ])
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
        XCTAssertEqual(sut.pasteboard.items, initialItems)
    }

    func testChunkUTF16SafeNeverSplitsSurrogatePairs() {
        // 9 emojis = 18 UTF-16 code units; max 16 must split after 8 emojis (16 units), not mid-surrogate.
        let emojis = String(repeating: "😀", count: 9)
        let chunks = TextInsertionService.chunkUTF16Safe(emojis, maxCodeUnits: 16)

        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0], String(repeating: "😀", count: 8))
        XCTAssertEqual(chunks[1], "😀")
        XCTAssertTrue(chunks.allSatisfy { $0.utf16.count <= 16 })
    }

    func testApplyIncrementalDeltaUsesTransientPasteForNewlinesAndLongText() async {
        let initialItems = MockPasteboard.textItems("prior")
        let pasteboard = MockPasteboard(initialChangeCount: 2, initialItems: initialItems)
        let sut = makeSUT(pasteboard: pasteboard, restoreGraceDuration: .milliseconds(10))

        let multilineApplied = await sut.service.applyIncrementalDelta(
            eraseCount: 2,
            insertText: "first line\nsecond line",
            expectedTarget: defaultTarget
        )
        XCTAssertTrue(multilineApplied)
        XCTAssertEqual(sut.deltaSender.ops, [
            .backspace(count: 2, userData: TextInsertionService.syntheticPasteUserData)
        ])
        XCTAssertEqual(sut.eventPoster.postedEvents.count, 1)
        XCTAssertEqual(pasteboard.items, initialItems)

        let longText = String(repeating: "a", count: 81)
        let longApplied = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: longText,
            expectedTarget: defaultTarget
        )
        XCTAssertTrue(longApplied)
        XCTAssertEqual(sut.eventPoster.postedEvents.count, 2)
        XCTAssertEqual(pasteboard.items, initialItems)
    }

    func testApplyIncrementalDeltaFailsSafelyOnFocusChangeWithoutSendingEvents() async {
        let sut = makeSUT()
        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 8888,
            bundleIdentifier: "com.apple.Terminal",
            localizedName: "Terminal"
        )

        let applied = await sut.service.applyIncrementalDelta(
            eraseCount: 4,
            insertText: "hello",
            expectedTarget: defaultTarget
        )

        XCTAssertFalse(applied)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testEraseTypedCharactersPostsDeletesOnlyWhenFocusMatches() async {
        let sut = makeSUT()

        await sut.service.eraseTypedCharacters(count: 12, expectedTarget: defaultTarget)
        XCTAssertEqual(sut.deltaSender.ops, [
            .backspace(count: 12, userData: TextInsertionService.syntheticPasteUserData)
        ])

        // Focus switched away: must NOT send backspaces to the wrong app!
        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 7777,
            bundleIdentifier: "com.apple.Notes",
            localizedName: "Notes"
        )
        await sut.service.eraseTypedCharacters(count: 5, expectedTarget: defaultTarget)
        XCTAssertEqual(sut.deltaSender.ops.count, 1)
    }

    // MARK: - Locked AXUIElement & Zero-Keystroke (Klack-Silent) Tests

    func testCaptureTargetElementCapturesSelectionAndInitialValueLength() {
        let element = MockAXElement(
            pid: 1234,
            role: kAXTextAreaRole as String,
            isSelectedTextSettable: true,
            isValueSettable: true,
            text: "Hello world",
            selectedRange: UTF16TextRange(location: 6, length: 5)
        )
        let driver = MockAXTextDriver(focusedElement: element)
        let sut = makeSUT(axDriver: driver)

        let captured = sut.service.captureTargetElement()

        XCTAssertNotNil(captured)
        XCTAssertEqual(captured?.app, defaultTarget)
        XCTAssertEqual(captured?.role, kAXTextAreaRole as String)
        XCTAssertEqual(captured?.isSecure, false)
        XCTAssertEqual(captured?.isNonEditable, false)
        XCTAssertEqual(captured?.supportsSelectedTextWrite, true)
        XCTAssertEqual(captured?.supportsValueWrite, true)
        XCTAssertEqual(captured?.initialSelectedRange, UTF16TextRange(location: 6, length: 5))
        XCTAssertEqual(captured?.initialValueLength, 11)
        XCTAssertEqual(sut.service.lockedTargetElement, captured)
    }

    func testClearLockedTargetAndStopAndCleanUpReleaseTargetLock() {
        let element = MockAXElement(pid: 1234, text: "abc", selectedRange: UTF16TextRange(location: 3, length: 0))
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))

        XCTAssertNotNil(sut.service.captureTargetElement())
        XCTAssertNotNil(sut.service.lockedTargetElement)

        sut.service.clearLockedTarget()
        XCTAssertNil(sut.service.lockedTargetElement)

        XCTAssertNotNil(sut.service.captureTargetApp())
        XCTAssertNotNil(sut.service.lockedTargetElement)

        sut.service.stopAndCleanUp()
        XCTAssertNil(sut.service.lockedTargetElement)
    }

    func testDirectAXSelectedTextWriteEmitsZeroKeystrokesAndNeverTouchesClipboard() async {
        let initialItems = MockPasteboard.textItems("keep untouched")
        let element = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: true,
            isValueSettable: false,
            text: "Hello ",
            selectedRange: UTF16TextRange(location: 6, length: 0)
        )
        let sut = makeSUT(
            pasteboard: MockPasteboard(initialChangeCount: 20, initialItems: initialItems),
            axDriver: MockAXTextDriver(focusedElement: element)
        )

        let target = sut.service.captureTargetElement()
        XCTAssertNotNil(target)

        let outcome = await sut.service.insert("world!", expectedTarget: target?.app)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertTrue(sut.service.lastUsedDirectAXWrite)
        XCTAssertEqual(element.snapshot { $0.text }, "Hello world!")
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertEqual(sut.pasteboard.changeCount, 20)
        XCTAssertEqual(sut.pasteboard.items, initialItems)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
    }

    func testDirectAXWorksWithoutPostEventAuthorization() async {
        let element = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: true,
            isValueSettable: true,
            text: "Draft: ",
            selectedRange: UTF16TextRange(location: 7, length: 0)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        sut.environment.postEventAuthorized = false

        let target = sut.service.captureTargetElement()
        let liveAllowed = await sut.service.canTypeLiveAtCursor(expectedTarget: target?.app)
        XCTAssertTrue(liveAllowed)

        let applied = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: "no key events needed",
            expectedTarget: target?.app
        )
        XCTAssertTrue(applied)
        XCTAssertEqual(element.snapshot { $0.text }, "Draft: no key events needed")
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testLockedTargetElementReceivesDirectAXInsertAfterAppSwitchWithoutTouchingNewAppOrClipboard() async {
        let initialItems = MockPasteboard.textItems("do not touch")
        let originalElement = MockAXElement(
            id: "notes-editor",
            pid: 1234,
            text: "Notes: ",
            selectedRange: UTF16TextRange(location: 7, length: 0)
        )
        let safariElement = MockAXElement(
            id: "safari-urlbar",
            pid: 9999,
            text: "https://example.com",
            selectedRange: UTF16TextRange(location: 19, length: 0)
        )
        let driver = MockAXTextDriver(focusedElement: originalElement)
        let sut = makeSUT(
            pasteboard: MockPasteboard(initialChangeCount: 3, initialItems: initialItems),
            axDriver: driver
        )

        let target = sut.service.captureTargetElement()
        XCTAssertEqual(target?.app, defaultTarget)

        // Simulate user switching to Safari AND changing focused element mid-dictation.
        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 9999,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari"
        )
        driver.withLock { $0.focusedElement = safariElement }

        let outcome = await sut.service.insert("still goes to Notes", expectedTarget: target?.app)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(originalElement.snapshot { $0.text }, "Notes: still goes to Notes")
        XCTAssertEqual(safariElement.snapshot { $0.text }, "https://example.com")
        XCTAssertEqual(driver.withLock { $0.copyFocusedCallCount }, 1) // Never re-queried global focus!
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertEqual(sut.pasteboard.items, initialItems)
    }

    func testLockedTargetElementHandlesLiveDeltaRevisionAfterCursorMoveAndAppSwitch() async {
        let element = MockAXElement(
            pid: 1234,
            text: "Intro. Outro",
            selectedRange: UTF16TextRange(location: 6, length: 0)
        )
        let driver = MockAXTextDriver(focusedElement: element)
        let sut = makeSUT(axDriver: driver)

        let target = sut.service.captureTargetElement()

        let step1 = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: " helo",
            expectedTarget: target?.app
        )
        XCTAssertTrue(step1)
        XCTAssertEqual(element.snapshot { $0.text }, "Intro. helo Outro")

        // User moves cursor to position 0 inside the same text box AND switches to Safari.
        element.snapshot { $0.selectedRange = UTF16TextRange(location: 0, length: 0) }
        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 9999,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari"
        )

        let step2 = await sut.service.applyIncrementalDelta(
            eraseCount: 4,
            insertText: "hello world",
            expectedTarget: target?.app
        )
        XCTAssertTrue(step2)
        XCTAssertEqual(element.snapshot { $0.text }, "Intro. hello world Outro")
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testDirectAXValueFallbackWhenSelectedTextIsNotSettable() async {
        let element = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: false,
            isValueSettable: true,
            isValueReadable: true,
            isSelectedTextRangeSettable: true,
            text: "StartEnd",
            selectedRange: UTF16TextRange(location: 5, length: 0)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))

        let target = sut.service.captureTargetElement()
        let liveSupported = await sut.service.canTypeLiveAtCursor(expectedTarget: target?.app)
        XCTAssertTrue(liveSupported)

        let applied = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: " middle ",
            expectedTarget: target?.app
        )
        XCTAssertTrue(applied)
        XCTAssertEqual(element.snapshot { $0.text }, "Start middle End")
        XCTAssertEqual(element.snapshot { $0.selectedRange }, UTF16TextRange(location: 13, length: 0))
        XCTAssertTrue(element.snapshot { $0.setSelectedTextCalls.isEmpty })
        XCTAssertEqual(element.snapshot { $0.setValueCalls }, ["Start middle End"])
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testDirectAXFallsBackToValueWhenSelectedTextWriteReturnsError() async {
        let element = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: true,
            isValueSettable: true,
            isValueReadable: true,
            text: "Prefix: ",
            selectedRange: UTF16TextRange(location: 8, length: 0)
        )
        element.setSelectedTextError = .attributeUnsupported
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))

        let target = sut.service.captureTargetElement()
        let outcome = await sut.service.insert("recovered via kAXValue", expectedTarget: target?.app)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(element.snapshot { $0.text }, "Prefix: recovered via kAXValue")
        XCTAssertEqual(element.snapshot { $0.setValueCalls }, ["Prefix: recovered via kAXValue"])
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
    }

    func testDirectAXReplacesInitiallyHighlightedSelectionOnFirstWrite() async {
        let element = MockAXElement(
            pid: 1234,
            text: "Fix typo now",
            selectedRange: UTF16TextRange(location: 4, length: 4)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))

        let target = sut.service.captureTargetElement()
        let first = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: "this",
            expectedTarget: target?.app
        )
        XCTAssertTrue(first)
        XCTAssertEqual(element.snapshot { $0.text }, "Fix this now")

        let second = await sut.service.applyIncrementalDelta(
            eraseCount: 4,
            insertText: "these words",
            expectedTarget: target?.app
        )
        XCTAssertTrue(second)
        XCTAssertEqual(element.snapshot { $0.text }, "Fix these words now")
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
    }

    func testDirectAXInsertHandlesNewlinesAndLongTextWithoutClipboardOrKeystrokes() async {
        let longParagraph = String(repeating: "Silent direct AX text. ", count: 10)
        let multiline = "Line 1\nLine 2\n" + longParagraph
        let initialItems = MockPasteboard.textItems("unchanged")
        let element = MockAXElement(
            pid: 1234,
            text: "",
            selectedRange: UTF16TextRange(location: 0, length: 0)
        )
        let sut = makeSUT(
            pasteboard: MockPasteboard(initialChangeCount: 5, initialItems: initialItems),
            axDriver: MockAXTextDriver(focusedElement: element)
        )

        let target = sut.service.captureTargetElement()
        let applied = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: multiline,
            expectedTarget: target?.app
        )

        XCTAssertTrue(applied)
        XCTAssertEqual(element.snapshot { $0.text }, multiline)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
        XCTAssertEqual(sut.pasteboard.items, initialItems)
    }

    func testIncrementalDeltaRevisionAndFullEraseViaAXEmitZeroDeleteEvents() async {
        let element = MockAXElement(
            pid: 1234,
            text: "Before | ",
            selectedRange: UTF16TextRange(location: 9, length: 0)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        let target = sut.service.captureTargetElement()

        _ = await sut.service.applyIncrementalDelta(eraseCount: 0, insertText: "first draft", expectedTarget: target?.app)
        XCTAssertEqual(element.snapshot { $0.text }, "Before | first draft")

        _ = await sut.service.applyIncrementalDelta(eraseCount: 5, insertText: "revision", expectedTarget: target?.app)
        XCTAssertEqual(element.snapshot { $0.text }, "Before | first revision")

        // Switch away before pressing Esc — must still erase ONLY Hush's text in original box with ZERO kVK_Delete!
        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 8888,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari"
        )
        await sut.service.eraseTypedCharacters(count: "first revision".count, expectedTarget: target?.app)

        XCTAssertEqual(element.snapshot { $0.text }, "Before | ")
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testScratchThatDeletionViaAXValueReplacementUsesExactUTF16LengthForEmojis() async {
        let element = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: false,
            isValueSettable: true,
            isValueReadable: true,
            text: "Mood: ",
            selectedRange: UTF16TextRange(location: 6, length: 0)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        let target = sut.service.captureTargetElement()

        let inserted = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: "happy 😀🎉",
            expectedTarget: target?.app
        )
        XCTAssertTrue(inserted)
        XCTAssertEqual(element.snapshot { $0.text }, "Mood: happy 😀🎉")

        // Erase the 2 emojis (2 Swift Characters, 4 UTF-16 code units!) via AX value replacement.
        await sut.service.eraseTypedCharacters(count: 2, expectedTarget: target?.app)
        XCTAssertEqual(element.snapshot { $0.text }, "Mood: happy ")

        // Erase remaining "happy ".
        await sut.service.eraseTypedCharacters(count: 6, expectedTarget: target?.app)
        XCTAssertEqual(element.snapshot { $0.text }, "Mood: ")
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
    }

    func testDirectAXValueRelocatesWrittenSpanIfEarlierTextEditedInSameField() async {
        let element = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: false,
            isValueSettable: true,
            isValueReadable: true,
            text: "End",
            selectedRange: UTF16TextRange(location: 0, length: 0)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        let target = sut.service.captureTargetElement()

        _ = await sut.service.applyIncrementalDelta(eraseCount: 0, insertText: "helo ", expectedTarget: target?.app)
        XCTAssertEqual(element.snapshot { $0.text }, "helo End")

        // User inserts "PREFIX " before Hush's span in the same box.
        element.snapshot { $0.text = "PREFIX helo End" }

        let revised = await sut.service.applyIncrementalDelta(
            eraseCount: 5,
            insertText: "hello ",
            expectedTarget: target?.app
        )
        XCTAssertTrue(revised)
        XCTAssertEqual(element.snapshot { $0.text }, "PREFIX hello End")
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
    }

    func testUnsupportedAXElementFallsBackToTransientClipboardPasteWhenOriginalAppStillFrontmost() async {
        let initialItems = MockPasteboard.textItems("original clipboard")
        let pasteboard = MockPasteboard(initialChangeCount: 4, initialItems: initialItems)
        let terminalElement = MockAXElement(
            pid: 1234,
            role: kAXTextAreaRole as String,
            isSelectedTextSettable: false,
            isValueSettable: false,
            isValueReadable: false,
            text: ""
        )
        let sut = makeSUT(
            pasteboard: pasteboard,
            axDriver: MockAXTextDriver(focusedElement: terminalElement),
            restoreGraceDuration: .milliseconds(10)
        )

        let target = sut.service.captureTargetElement()
        let outcome = await sut.service.insert("ls -la", expectedTarget: target?.app)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertFalse(sut.service.lastUsedDirectAXWrite)
        XCTAssertEqual(sut.eventPoster.postedEvents.count, 1)
        XCTAssertEqual(pasteboard.items, initialItems)
        XCTAssertFalse(pasteboard.hasTransientMarkers)
    }

    func testUnsupportedAXWithSwitchedAppRefusesBlindPasteAndPreservesClipboard() async {
        let initialItems = MockPasteboard.textItems("safe clipboard")
        let pasteboard = MockPasteboard(initialChangeCount: 15, initialItems: initialItems)
        let unsupportedTerminal = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: false,
            isValueSettable: false,
            isValueReadable: false
        )
        let sut = makeSUT(
            pasteboard: pasteboard,
            axDriver: MockAXTextDriver(focusedElement: unsupportedTerminal)
        )

        let target = sut.service.captureTargetElement()

        // Switch frontmost app to Safari while AX write is unsupported in Terminal.
        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 9999,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari"
        )

        let outcome = await sut.service.insert("rm -rf /should-not-paste", expectedTarget: target?.app)

        XCTAssertEqual(outcome, .failed(.focusChanged))
        XCTAssertEqual(pasteboard.changeCount, 15)
        XCTAssertEqual(pasteboard.items, initialItems)
        XCTAssertTrue(pasteboard.writeHistory.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
    }

    func testUnsupportedAXWithSwitchedAppRefusesLiveDeltaAndErase() async {
        let unsupportedTerminal = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: false,
            isValueSettable: false,
            isValueReadable: false
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: unsupportedTerminal))
        let target = sut.service.captureTargetElement()

        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 9999,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari"
        )

        let deltaApplied = await sut.service.applyIncrementalDelta(
            eraseCount: 2,
            insertText: "wrong app",
            expectedTarget: target?.app
        )
        await sut.service.eraseTypedCharacters(count: 4, expectedTarget: target?.app)

        XCTAssertFalse(deltaApplied)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testInvalidatedLockedElementNeverFallsBackToBlindPaste() async {
        let initialItems = MockPasteboard.textItems("keep me")
        let pasteboard = MockPasteboard(initialChangeCount: 8, initialItems: initialItems)
        let element = MockAXElement(
            pid: 1234,
            text: "Tab text",
            selectedRange: UTF16TextRange(location: 8, length: 0)
        )
        let sut = makeSUT(
            pasteboard: pasteboard,
            axDriver: MockAXTextDriver(focusedElement: element)
        )

        let target = sut.service.captureTargetElement()
        element.snapshot { $0.isInvalidated = true }

        // Even while the same app is still frontmost, an invalidated element (closed tab) must NOT blind-paste.
        let outcomeSameApp = await sut.service.insert("Recover me", expectedTarget: target?.app)
        XCTAssertEqual(outcomeSameApp, .failed(.noFocusedElement))
        XCTAssertNil(sut.service.lockedTargetElement)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertEqual(pasteboard.items, initialItems)

        let liveDelta = await sut.service.applyIncrementalDelta(eraseCount: 0, insertText: "x", expectedTarget: target?.app)
        XCTAssertFalse(liveDelta)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
    }

    func testSecureFieldLockedTargetRefusesAXWriteClipboardAndKeystrokes() async {
        let initialItems = MockPasteboard.textItems("clipboard intact")
        let pasteboard = MockPasteboard(initialChangeCount: 6, initialItems: initialItems)
        let secureField = MockAXElement(
            pid: 1234,
            role: kAXTextFieldRole as String,
            subrole: kAXSecureTextFieldSubrole as String,
            isSecure: true,
            isSelectedTextSettable: true,
            isValueSettable: true,
            text: ""
        )
        let sut = makeSUT(
            pasteboard: pasteboard,
            axDriver: MockAXTextDriver(focusedElement: secureField)
        )

        let target = sut.service.captureTargetElement()
        XCTAssertEqual(target?.isSecure, true)

        let canType = await sut.service.canTypeLiveAtCursor(expectedTarget: target?.app)
        XCTAssertFalse(canType)
        let deltaApplied = await sut.service.applyIncrementalDelta(eraseCount: 0, insertText: "secret", expectedTarget: target?.app)
        XCTAssertFalse(deltaApplied)
        await sut.service.eraseTypedCharacters(count: 3, expectedTarget: target?.app)

        let outcome = await sut.service.insert("secret", expectedTarget: target?.app)
        XCTAssertEqual(outcome, .failed(.securePasswordField))
        XCTAssertEqual(secureField.snapshot { $0.text }, "")
        XCTAssertTrue(secureField.snapshot { $0.setSelectedTextCalls.isEmpty })
        XCTAssertTrue(secureField.snapshot { $0.setValueCalls.isEmpty })
        XCTAssertEqual(pasteboard.changeCount, 6)
        XCTAssertTrue(pasteboard.writeHistory.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
    }

    func testElementBecomingSecureMidDictationRefusesMutation() async {
        let element = MockAXElement(
            pid: 1234,
            text: "ok ",
            selectedRange: UTF16TextRange(location: 3, length: 0)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        let target = sut.service.captureTargetElement()

        let appliedInitial = await sut.service.applyIncrementalDelta(eraseCount: 0, insertText: "hi", expectedTarget: target?.app)
        XCTAssertTrue(appliedInitial)
        element.snapshot { $0.isSecure = true }

        let outcome = await sut.service.insert("password", expectedTarget: target?.app)
        XCTAssertEqual(outcome, .failed(.securePasswordField))
        XCTAssertEqual(element.snapshot { $0.text }, "ok hi")
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
    }

    func testNonEditableLockedTargetRefusesAXWriteAndPaste() async {
        let element = MockAXElement(
            pid: 1234,
            role: kAXButtonRole as String,
            isNonEditable: true,
            isSelectedTextSettable: false,
            isValueSettable: false
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        let target = sut.service.captureTargetElement()

        let canType = await sut.service.canTypeLiveAtCursor(expectedTarget: target?.app)
        XCTAssertFalse(canType)
        let outcome = await sut.service.insert("nope", expectedTarget: target?.app)
        XCTAssertEqual(outcome, .failed(.nonEditableElement))
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
    }

    func testCanTypeLiveAtCursorReturnsFalseForInvalidatedOrSecureLockedElement() async {
        let element = MockAXElement(pid: 1234, text: "abc", selectedRange: UTF16TextRange(location: 3, length: 0))
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        let target = sut.service.captureTargetElement()

        let initiallyAllowed = await sut.service.canTypeLiveAtCursor(expectedTarget: target?.app)
        XCTAssertTrue(initiallyAllowed)

        element.snapshot { $0.isInvalidated = true }
        let afterInvalidation = await sut.service.canTypeLiveAtCursor(expectedTarget: target?.app)
        XCTAssertFalse(afterInvalidation)
        XCTAssertNil(sut.service.lockedTargetElement)
    }

    func testReplacingUTF16RangeClampsOutOfBoundsAndNeverSplitsSurrogates() {
        // "a😀b" UTF-16 layout: [0]='a', [1]=lead, [2]=trail, [3]='b'
        let sample = "a😀b"

        // Zero-length caret pointing at trail surrogate snaps before emoji without deleting it.
        let inserted = TextInsertionService.replacingUTF16Range(
            in: sample,
            range: UTF16TextRange(location: 2, length: 0),
            with: "X"
        )
        XCTAssertEqual(inserted.result, "aX😀b")
        XCTAssertEqual(inserted.appliedRange, UTF16TextRange(location: 1, length: 0))

        // Non-zero range landing inside surrogate pair expands to full emoji.
        let replaced = TextInsertionService.replacingUTF16Range(
            in: sample,
            range: UTF16TextRange(location: 2, length: 1),
            with: "!"
        )
        XCTAssertEqual(replaced.result, "a!b")
        XCTAssertEqual(replaced.appliedRange, UTF16TextRange(location: 1, length: 2))

        // Negative location and huge length clamp safely without crashing.
        let clampedLow = TextInsertionService.replacingUTF16Range(
            in: sample,
            range: UTF16TextRange(location: -5, length: 1),
            with: "Z"
        )
        XCTAssertEqual(clampedLow.result, "Z😀b")

        let clampedHigh = TextInsertionService.replacingUTF16Range(
            in: sample,
            range: UTF16TextRange(location: 99, length: Int.max),
            with: "?"
        )
        XCTAssertEqual(clampedHigh.result, "a😀b?")
    }

    func testErasedUTF16LengthAccountsForEmojisAndCombiningMarks() {
        let emojiText = "Hi 😀🇺🇸" // "Hi " (3) + "😀" (2) + "🇺🇸" (4) = 9 UTF-16 units
        XCTAssertEqual(TextInsertionService.erasedUTF16Length(eraseCount: 1, in: emojiText), 4)
        XCTAssertEqual(TextInsertionService.erasedUTF16Length(eraseCount: 2, in: emojiText), 6)
        XCTAssertEqual(TextInsertionService.erasedUTF16Length(eraseCount: 99, in: emojiText, clampToWrittenText: true), 9)

        let combining = "cafe\u{0301}" // "é" is 1 Character, 2 UTF-16 units
        XCTAssertEqual(TextInsertionService.erasedUTF16Length(eraseCount: 1, in: combining), 2)
        XCTAssertEqual(TextInsertionService.erasedUTF16Length(eraseCount: 3, in: ""), 3)
    }

    func testDirectAXHandlesEmojiAndMultilineDeltaRevisionAndEraseCleanly() async {
        let element = MockAXElement(
            pid: 1234,
            text: "Note:\n",
            selectedRange: UTF16TextRange(location: 6, length: 0)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        let target = sut.service.captureTargetElement()

        let step1 = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: "Row 1 😀\nRow 2",
            expectedTarget: target?.app
        )
        XCTAssertTrue(step1)
        XCTAssertEqual(element.snapshot { $0.text }, "Note:\nRow 1 😀\nRow 2")

        let step2 = await sut.service.applyIncrementalDelta(
            eraseCount: 7, // "\nRow 2" (6) + "😀" (1 Character, 2 UTF-16 units)
            insertText: " 🎉\nDone!",
            expectedTarget: target?.app
        )
        XCTAssertTrue(step2)
        XCTAssertEqual(element.snapshot { $0.text }, "Note:\nRow 1  🎉\nDone!")

        await sut.service.eraseTypedCharacters(
            count: "Row 1  🎉\nDone!".count,
            expectedTarget: target?.app
        )
        XCTAssertEqual(element.snapshot { $0.text }, "Note:\n")
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertTrue(sut.pasteboard.writeHistory.isEmpty)
    }

    // MARK: - Electron/Antigravity Silent No-Op AX & Zero-Klack Menu Paste Tests

    func testSilentNoOpAXSelectedTextFallsBackToMenuPasteWithZeroKeystrokes() async {
        let initialItems = MockPasteboard.textItems("original clipboard")
        let pasteboard = MockPasteboard(initialChangeCount: 4, initialItems: initialItems)
        let antigravityApp = TargetAppSnapshot(
            processIdentifier: 4321,
            bundleIdentifier: "com.google.antigravity",
            localizedName: "Antigravity"
        )
        let electronElement = MockAXElement(
            pid: 4321,
            isSelectedTextSettable: true,
            isValueSettable: false,
            isValueReadable: true,
            text: "Prompt: ",
            selectedRange: UTF16TextRange(location: 8, length: 0)
        )
        electronElement.silentNoOpSelectedText = true

        let menuPaste = MockMenuPasteActionPerformer(canPerform: true, shouldSucceed: true)
        let frontmost = MockFrontmostAppProvider()
        frontmost.currentApp = antigravityApp

        let sut = makeSUT(
            frontmost: frontmost,
            pasteboard: pasteboard,
            axDriver: MockAXTextDriver(focusedElement: electronElement),
            menuPastePerformer: menuPaste,
            restoreGraceDuration: .milliseconds(10)
        )

        let target = sut.service.captureTargetElement()
        let outcome = await sut.service.insert("Fix the bug", expectedTarget: target?.app)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertFalse(sut.service.lastUsedDirectAXWrite)
        XCTAssertTrue(sut.service.lastUsedMenuPasteAction)
        XCTAssertEqual(electronElement.snapshot { $0.setSelectedTextCalls }, ["Fix the bug"])
        XCTAssertEqual(menuPaste.snapshot { $0.performedPIDs }, [4321])
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertEqual(
            pasteboard.writeHistory,
            [
                .transient("Fix the bug"),
                .restore(PasteboardSnapshot(changeCount: 4, items: initialItems))
            ]
        )
        XCTAssertEqual(pasteboard.items, initialItems)
        XCTAssertFalse(pasteboard.hasTransientMarkers)
    }

    func testSilentNoOpAXSelectedTextAndValueMarksDirectAXBrokenAndSkipsRetries() async {
        let initialItems = MockPasteboard.textItems("keep me")
        let pasteboard = MockPasteboard(initialChangeCount: 2, initialItems: initialItems)
        let electronElement = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: true,
            isValueSettable: true,
            isValueReadable: true,
            text: "Hello",
            selectedRange: UTF16TextRange(location: 5, length: 0)
        )
        electronElement.silentNoOpSelectedText = true
        electronElement.silentNoOpValue = true

        let menuPaste = MockMenuPasteActionPerformer(canPerform: true, shouldSucceed: true)
        let sut = makeSUT(
            pasteboard: pasteboard,
            axDriver: MockAXTextDriver(focusedElement: electronElement),
            menuPastePerformer: menuPaste,
            restoreGraceDuration: .milliseconds(10)
        )

        let target = sut.service.captureTargetElement()

        let first = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: " world",
            expectedTarget: target?.app
        )
        // Once direct AX is detected as a silent no-op, live delta falls back to
        // legacy CGEvent live typing so Electron/Antigravity gets live word-by-word typing.
        XCTAssertTrue(first)
        XCTAssertEqual(electronElement.snapshot { $0.setSelectedTextCalls.count }, 1)
        XCTAssertEqual(electronElement.snapshot { $0.setValueCalls.count }, 1)
        XCTAssertTrue(menuPaste.snapshot { $0.performedPIDs }.isEmpty)
        XCTAssertEqual(sut.deltaSender.ops, [.unicode(text: " world", userData: TextInsertionService.syntheticPasteUserData)])

        // Second delta skips broken direct AX immediately (zero retries) and uses live typing.
        let second = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: "!",
            expectedTarget: target?.app
        )
        XCTAssertTrue(second)
        XCTAssertEqual(electronElement.snapshot { $0.setSelectedTextCalls.count }, 1)
        XCTAssertEqual(electronElement.snapshot { $0.setValueCalls.count }, 1)
        XCTAssertTrue(menuPaste.snapshot { $0.performedPIDs }.isEmpty)
        XCTAssertEqual(sut.deltaSender.ops, [
            .unicode(text: " world", userData: TextInsertionService.syntheticPasteUserData),
            .unicode(text: "!", userData: TextInsertionService.syntheticPasteUserData)
        ])

        // Atomic final insert uses zero-Klack Edit → Paste directly.
        let finalOutcome = await sut.service.insert(" world!", expectedTarget: target?.app, persistClipboard: true)
        XCTAssertEqual(finalOutcome, .pasted)
        XCTAssertTrue(sut.service.lastUsedMenuPasteAction)
        XCTAssertEqual(menuPaste.snapshot { $0.performedPIDs }, [1234])
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)

        // Revision requiring eraseCount > 0 falls back cleanly to legacy backspace + unicode.
        let revision = await sut.service.applyIncrementalDelta(
            eraseCount: 5,
            insertText: "everyone",
            expectedTarget: target?.app
        )
        XCTAssertTrue(revision)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)

        await sut.service.eraseTypedCharacters(count: 5, expectedTarget: target?.app)
        XCTAssertEqual(pasteboard.items, MockPasteboard.textItems(" world!"))
    }

    func testSilentNoOpAXWithSwitchedAppRefusesMenuPasteAndPreservesClipboard() async {
        let initialItems = MockPasteboard.textItems("safe clipboard")
        let pasteboard = MockPasteboard(initialChangeCount: 10, initialItems: initialItems)
        let electronElement = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: true,
            isValueSettable: false,
            isValueReadable: true,
            text: "draft",
            selectedRange: UTF16TextRange(location: 5, length: 0)
        )
        electronElement.silentNoOpSelectedText = true

        let menuPaste = MockMenuPasteActionPerformer(canPerform: true, shouldSucceed: true)
        let sut = makeSUT(
            pasteboard: pasteboard,
            axDriver: MockAXTextDriver(focusedElement: electronElement),
            menuPastePerformer: menuPaste
        )

        let target = sut.service.captureTargetElement()
        sut.frontmost.currentApp = TargetAppSnapshot(
            processIdentifier: 9999,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari"
        )

        let outcome = await sut.service.insert("do not paste here", expectedTarget: target?.app)
        XCTAssertEqual(outcome, .failed(.focusChanged))
        XCTAssertTrue(menuPaste.snapshot { $0.performedPIDs.isEmpty })
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertEqual(pasteboard.items, initialItems)
    }

    func testMenuPastePreferredOverCGEventWhenDirectAXUnsupportedEvenWithoutPostEvent() async {
        let initialItems = MockPasteboard.textItems("prior")
        let pasteboard = MockPasteboard(initialChangeCount: 1, initialItems: initialItems)
        let unsupportedElement = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: false,
            isValueSettable: false,
            isValueReadable: false
        )
        let menuPaste = MockMenuPasteActionPerformer(canPerform: true, shouldSucceed: true)
        let sut = makeSUT(
            pasteboard: pasteboard,
            axDriver: MockAXTextDriver(focusedElement: unsupportedElement),
            menuPastePerformer: menuPaste,
            restoreGraceDuration: .milliseconds(10)
        )
        sut.environment.postEventAuthorized = false

        let target = sut.service.captureTargetElement()
        let outcome = await sut.service.insert("Zero Klack paste", expectedTarget: target?.app)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertFalse(sut.service.lastUsedDirectAXWrite)
        XCTAssertTrue(sut.service.lastUsedMenuPasteAction)
        XCTAssertEqual(menuPaste.snapshot { $0.performedPIDs }, [1234])
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertEqual(pasteboard.items, initialItems)
    }

    func testMenuPasteFailureFallsBackToSyntheticCGEvent() async {
        let initialItems = MockPasteboard.textItems("prior")
        let pasteboard = MockPasteboard(initialChangeCount: 1, initialItems: initialItems)
        let unsupportedElement = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: false,
            isValueSettable: false,
            isValueReadable: false
        )
        let menuPaste = MockMenuPasteActionPerformer(canPerform: true, shouldSucceed: false)
        let sut = makeSUT(
            pasteboard: pasteboard,
            axDriver: MockAXTextDriver(focusedElement: unsupportedElement),
            menuPastePerformer: menuPaste,
            restoreGraceDuration: .milliseconds(10)
        )

        let target = sut.service.captureTargetElement()
        let outcome = await sut.service.insert("Fallback paste", expectedTarget: target?.app)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertFalse(sut.service.lastUsedMenuPasteAction)
        XCTAssertEqual(menuPaste.snapshot { $0.performedPIDs }, [1234])
        XCTAssertEqual(sut.eventPoster.postedEvents.count, 1)
        XCTAssertEqual(pasteboard.items, initialItems)
    }

    func testCopyTextPermanentlyCancelsPendingTransientRestore() async {
        let initialItems = MockPasteboard.textItems("old clipboard")
        let pasteboard = MockPasteboard(initialChangeCount: 1, initialItems: initialItems)
        let sut = makeSUT(
            pasteboard: pasteboard,
            restoreGraceDuration: .seconds(5)
        )

        let insertTask = Task { @MainActor in
            await sut.service.insert("transient text", expectedTarget: defaultTarget)
        }

        while sut.eventPoster.postedEvents.isEmpty {
            await Task.yield()
        }

        XCTAssertEqual(pasteboard.currentString, "transient text")
        XCTAssertTrue(pasteboard.hasTransientMarkers)

        let copied = sut.service.copyTextPermanently("Final dictated transcript")
        XCTAssertTrue(copied)
        XCTAssertEqual(pasteboard.currentString, "Final dictated transcript")
        XCTAssertFalse(pasteboard.hasTransientMarkers)

        let insertOutcome = await insertTask.value
        XCTAssertEqual(insertOutcome, .pasted)

        // Calling stopAndCleanUp or letting timers pass must NOT overwrite the copied final transcript.
        sut.service.stopAndCleanUp()
        XCTAssertEqual(pasteboard.currentString, "Final dictated transcript")
        XCTAssertFalse(pasteboard.hasTransientMarkers)
        XCTAssertFalse(pasteboard.writeHistory.contains {
            if case .restore = $0 { return true }
            return false
        })
    }

    func testVerifyCommittedSpanIntactReportsTrueFalseAndNil() async {
        let element = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: true,
            isValueSettable: true,
            isValueReadable: true,
            text: "Intro ",
            selectedRange: UTF16TextRange(location: 6, length: 0)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        let target = sut.service.captureTargetElement()

        let applied = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: "hello world",
            expectedTarget: target?.app
        )
        XCTAssertTrue(applied)

        // Exact match at tracked insertion range.
        let intactExact = await sut.service.verifyCommittedSpanIntact("hello world", expectedTarget: target?.app)
        XCTAssertEqual(intactExact, true)

        // Earlier text shifted before Hush's span -> still intact at nearest anchor.
        element.snapshot { $0.text = "NEW PREFIX Intro hello world" }
        let intactShifted = await sut.service.verifyCommittedSpanIntact("hello world", expectedTarget: target?.app)
        XCTAssertEqual(intactShifted, true)

        // User manually backspaced/edited inside Hush's span -> false!
        element.snapshot { $0.text = "NEW PREFIX Intro helo world" }
        let diverged = await sut.service.verifyCommittedSpanIntact("hello world", expectedTarget: target?.app)
        XCTAssertEqual(diverged, false)

        // Unreadable AX value (e.g. Electron/Terminal) -> nil.
        element.snapshot { $0.isValueReadable = false }
        let unreadable = await sut.service.verifyCommittedSpanIntact("hello world", expectedTarget: target?.app)
        XCTAssertNil(unreadable)

        // Secure field -> nil.
        element.snapshot {
            $0.isValueReadable = true
            $0.isSecure = true
        }
        let secure = await sut.service.verifyCommittedSpanIntact("hello world", expectedTarget: target?.app)
        XCTAssertNil(secure)
    }

    func testDirectAXValueNeverOverwritesUserEditedFieldOnDivergence() async {
        let element = MockAXElement(
            pid: 1234,
            isSelectedTextSettable: false,
            isValueSettable: true,
            isValueReadable: true,
            text: "Start: ",
            selectedRange: UTF16TextRange(location: 7, length: 0)
        )
        let sut = makeSUT(axDriver: MockAXTextDriver(focusedElement: element))
        let target = sut.service.captureTargetElement()

        let inserted = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: "first draft",
            expectedTarget: target?.app
        )
        XCTAssertTrue(inserted)
        XCTAssertEqual(element.snapshot { $0.text }, "Start: first draft")
        let callsBeforeUserEdit = element.snapshot { $0.setValueCalls.count }

        // User manually edits inside Hush's tracked span.
        element.snapshot { $0.text = "Start: my manual edit" }

        let revised = await sut.service.applyIncrementalDelta(
            eraseCount: 5,
            insertText: "final",
            expectedTarget: target?.app
        )
        XCTAssertFalse(revised)
        XCTAssertEqual(element.snapshot { $0.text }, "Start: my manual edit")
        XCTAssertEqual(element.snapshot { $0.setValueCalls.count }, callsBeforeUserEdit)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)

        // Erase must also refuse to touch the user's edited field.
        await sut.service.eraseTypedCharacters(count: 5, expectedTarget: target?.app)
        XCTAssertEqual(element.snapshot { $0.text }, "Start: my manual edit")
        XCTAssertEqual(element.snapshot { $0.setValueCalls.count }, callsBeforeUserEdit)
        XCTAssertTrue(sut.deltaSender.ops.isEmpty)
    }

    func testLiveDeltaPrefersMenuPasteForNewlinesAndLongText() async {
        let initialItems = MockPasteboard.textItems("prior")
        let pasteboard = MockPasteboard(initialChangeCount: 2, initialItems: initialItems)
        let menuPaste = MockMenuPasteActionPerformer(canPerform: true, shouldSucceed: true)
        let sut = makeSUT(
            pasteboard: pasteboard,
            menuPastePerformer: menuPaste,
            restoreGraceDuration: .milliseconds(10)
        )

        let applied = await sut.service.applyIncrementalDelta(
            eraseCount: 0,
            insertText: "line one\nline two",
            expectedTarget: defaultTarget
        )
        XCTAssertTrue(applied)
        XCTAssertTrue(sut.service.lastUsedMenuPasteAction)
        XCTAssertEqual(menuPaste.snapshot { $0.performedPIDs }, [1234])
        XCTAssertTrue(sut.eventPoster.postedEvents.isEmpty)
        XCTAssertEqual(pasteboard.items, initialItems)
    }
}

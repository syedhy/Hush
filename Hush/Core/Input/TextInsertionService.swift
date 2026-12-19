import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Snapshot of the frontmost application captured when dictation begins.
struct TargetAppSnapshot: Equatable, Sendable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let localizedName: String?
}

/// UTF-16 range compatible with `CFRange` and `NSString` indexing used by macOS Accessibility APIs.
struct UTF16TextRange: Equatable, Sendable {
    var location: Int
    var length: Int

    var upperBound: Int { location + length }
}

/// Snapshot describing the exact Accessibility element and insertion anchor captured when dictation begins.
struct TargetElementSnapshot: Equatable, Sendable {
    let app: TargetAppSnapshot
    let role: String?
    let subrole: String?
    let isSecure: Bool
    let isNonEditable: Bool
    let supportsSelectedTextWrite: Bool
    let supportsValueWrite: Bool
    let initialSelectedRange: UTF16TextRange?
    let initialValueLength: Int?
    let elementID: UUID

    init(
        app: TargetAppSnapshot,
        role: String? = nil,
        subrole: String? = nil,
        isSecure: Bool = false,
        isNonEditable: Bool = false,
        supportsSelectedTextWrite: Bool = false,
        supportsValueWrite: Bool = false,
        initialSelectedRange: UTF16TextRange? = nil,
        initialValueLength: Int? = nil,
        elementID: UUID = UUID()
    ) {
        self.app = app
        self.role = role
        self.subrole = subrole
        self.isSecure = isSecure
        self.isNonEditable = isNonEditable
        self.supportsSelectedTextWrite = supportsSelectedTextWrite
        self.supportsValueWrite = supportsValueWrite
        self.initialSelectedRange = initialSelectedRange
        self.initialValueLength = initialValueLength
        self.elementID = elementID
    }
}

/// Opaque Sendable handle to an Accessibility UI element (wraps `AXUIElement` in production or a mock in tests).
protocol AXElementHandle: AnyObject, Sendable {}

/// Production wrapper around `AXUIElement`.
/// `AXUIElement` is an immutable CoreFoundation reference safe to pass across threads for AX API calls.
final class LiveAXElementHandle: AXElementHandle, @unchecked Sendable {
    let element: AXUIElement

    init(_ element: AXUIElement) {
        self.element = element
    }
}

/// Result of inspecting an `AXElementHandle` for editing capabilities and selection state.
struct AXElementInspection: Equatable, Sendable {
    var role: String?
    var subrole: String?
    var isSecure: Bool
    var isNonEditable: Bool
    var isSelectedTextSettable: Bool
    var isValueSettable: Bool
    var isValueReadable: Bool
    var isSelectedTextRangeSettable: Bool
    var selectedRange: UTF16TextRange?
    var currentValueLength: Int?
    var value: String?

    init(
        role: String? = nil,
        subrole: String? = nil,
        isSecure: Bool = false,
        isNonEditable: Bool = false,
        isSelectedTextSettable: Bool = false,
        isValueSettable: Bool = false,
        isValueReadable: Bool? = nil,
        isSelectedTextRangeSettable: Bool = false,
        selectedRange: UTF16TextRange? = nil,
        currentValueLength: Int? = nil,
        value: String? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.isSecure = isSecure
        self.isNonEditable = isNonEditable
        self.isSelectedTextSettable = isSelectedTextSettable
        self.isValueSettable = isValueSettable
        self.isValueReadable = isValueReadable ?? (value != nil || currentValueLength != nil || isValueSettable)
        self.isSelectedTextRangeSettable = isSelectedTextRangeSettable
        self.selectedRange = selectedRange
        self.currentValueLength = currentValueLength ?? value?.utf16.count
        self.value = value
    }
}

/// Result of attempting a direct Accessibility API text mutation.
enum AXTextMutationResult: Equatable, Sendable {
    case success(newSelectedRange: UTF16TextRange?, newValueLength: Int?)
    case invalidElement
    case unsupported
    case permissionDenied
    case secureField
    case failed(rawError: Int32)
}

/// Tracks Hush's insertion anchor inside a locked Accessibility element across incremental mutations.
struct AXMutationState: Equatable, Sendable {
    var insertionStartUTF16: Int?
    var pendingInitialReplaceLength: Int
    var writtenText: String
    var lastKnownValueLength: Int?
    var usedSelectedTextStrategy: Bool

    init(
        insertionStartUTF16: Int? = nil,
        pendingInitialReplaceLength: Int = 0,
        writtenText: String = "",
        lastKnownValueLength: Int? = nil,
        usedSelectedTextStrategy: Bool = false
    ) {
        self.insertionStartUTF16 = insertionStartUTF16
        self.pendingInitialReplaceLength = pendingInitialReplaceLength
        self.writtenText = writtenText
        self.lastKnownValueLength = lastKnownValueLength
        self.usedSelectedTextStrategy = usedSelectedTextStrategy
    }
}

/// Result wrapper for `AXTextDriving` operations (`AXError` does not conform to `Swift.Error`).
enum AXDriverResult<Value: Sendable>: Sendable {
    case success(Value)
    case failure(AXError)
}

/// Abstraction over macOS Accessibility element capture and direct zero-keystroke text mutations.
protocol AXTextDriving: AnyObject, Sendable {
    func copyFocusedElement() -> AXDriverResult<any AXElementHandle>
    func copyFocusedElement(forProcessIdentifier pid: pid_t) -> AXDriverResult<any AXElementHandle>
    func copyPID(of handle: any AXElementHandle) -> pid_t?
    func inspectElement(_ handle: any AXElementHandle, includeValue: Bool) -> AXDriverResult<AXElementInspection>
    func copyValue(of handle: any AXElementHandle) -> AXDriverResult<String>
    func copySelectedRange(of handle: any AXElementHandle) -> AXDriverResult<UTF16TextRange>
    func setSelectedRange(_ range: UTF16TextRange, on handle: any AXElementHandle) -> AXError
    func setSelectedText(_ text: String, on handle: any AXElementHandle) -> AXError
    func setValue(_ value: String, on handle: any AXElementHandle) -> AXError
}

/// Reasons an insertion fell back to placing the transcript persistently on the clipboard.
enum ClipboardFallbackReason: Equatable, Sendable {
    case accessibilityDenied
    case postEventDenied
    case pasteEventFailed
}

/// Reasons an insertion could not paste or copy automatically.
enum TextInsertionFailureReason: Equatable, Sendable {
    case emptyText
    case securePasswordField
    case secureEventInputActive
    case targetAppUnavailable
    case focusChanged
    case noFocusedElement
    case nonEditableElement
    case clipboardWriteFailed
}

/// Outcome of attempting to insert transcribed text into the target application.
enum TextInsertionOutcome: Equatable, Sendable {
    case pasted
    case copiedToClipboard(ClipboardFallbackReason)
    case failed(TextInsertionFailureReason)
}

/// Result of inspecting the currently focused Accessibility UI element.
enum FocusedElementCheckResult: Equatable, Sendable {
    case editableOrAllowed
    case accessibilityDenied
    case securePasswordField
    case noFocusedElement
    case nonEditableElement
}

/// A single pasteboard data representation captured eagerly in memory.
struct PasteboardRepresentation: Equatable, Sendable {
    let type: NSPasteboard.PasteboardType
    let data: Data
}

/// An eagerly copied pasteboard item snapshot.
struct PasteboardItemSnapshot: Equatable, Sendable {
    let representations: [PasteboardRepresentation]
}

/// Complete snapshot of pasteboard contents and `changeCount` at capture time.
struct PasteboardSnapshot: Equatable, Sendable {
    let changeCount: Int
    let items: [PasteboardItemSnapshot]
}

/// Protocol for services that capture target context and insert dictated text.
@MainActor
protocol TextInserting: AnyObject, AppResource {
    var lockedTargetElement: TargetElementSnapshot? { get }
    func captureTargetApp() -> TargetAppSnapshot?
    func captureTargetElement() -> TargetElementSnapshot?
    func clearLockedTarget()
    func insert(_ text: String, expectedTarget: TargetAppSnapshot?) async -> TextInsertionOutcome
    func insert(_ text: String, expectedTarget: TargetAppSnapshot?, persistClipboard: Bool) async -> TextInsertionOutcome
    func canTypeLiveAtCursor(expectedTarget: TargetAppSnapshot?) async -> Bool
    func applyIncrementalDelta(eraseCount: Int, insertText: String, expectedTarget: TargetAppSnapshot?) async -> Bool
    func eraseTypedCharacters(count: Int, expectedTarget: TargetAppSnapshot?) async
    @discardableResult
    func copyTextPermanently(_ text: String) -> Bool
    func verifyCommittedSpanIntact(_ expectedText: String, expectedTarget: TargetAppSnapshot?) async -> Bool?
}

extension TextInserting {
    func insert(_ text: String, expectedTarget: TargetAppSnapshot?, persistClipboard: Bool) async -> TextInsertionOutcome {
        await insert(text, expectedTarget: expectedTarget)
    }

    var lockedTargetElement: TargetElementSnapshot? {
        nil
    }

    func captureTargetElement() -> TargetElementSnapshot? {
        guard let app = captureTargetApp() else { return nil }
        return TargetElementSnapshot(app: app)
    }

    func clearLockedTarget() {}

    func canTypeLiveAtCursor(expectedTarget: TargetAppSnapshot?) async -> Bool {
        false
    }

    func applyIncrementalDelta(eraseCount: Int, insertText: String, expectedTarget: TargetAppSnapshot?) async -> Bool {
        false
    }

    func eraseTypedCharacters(count: Int, expectedTarget: TargetAppSnapshot?) async {}

    @discardableResult
    func copyTextPermanently(_ text: String) -> Bool {
        false
    }

    func verifyCommittedSpanIntact(_ expectedText: String, expectedTarget: TargetAppSnapshot?) async -> Bool? {
        nil
    }
}

/// Checks Accessibility trust, PostEvent permission, Secure Event Input, and focused AX element.
@MainActor
protocol TextInsertionEnvironmentChecking: AnyObject {
    func isAccessibilityTrusted() -> Bool
    func isPostEventAuthorized() -> Bool
    func isSecureEventInputEnabled() -> Bool
    func inspectFocusedElement() async -> FocusedElementCheckResult
}

/// Provides the currently active frontmost application.
@MainActor
protocol FrontmostApplicationProviding: AnyObject {
    func frontmostApplication() -> TargetAppSnapshot?
}

/// Abstraction over `NSPasteboard` for snapshot, transient/persistent writes, and restoration.
@MainActor
protocol PasteboardAccessing: AnyObject {
    var changeCount: Int { get }
    func captureSnapshot(maxTotalBytes: Int) -> PasteboardSnapshot
    func writeTransientString(_ string: String) -> Bool
    func writePersistentString(_ string: String) -> Bool
    @discardableResult
    func restoreSnapshot(_ snapshot: PasteboardSnapshot) -> Bool
}

/// Resolves the layout-aware virtual key code corresponding to `'v'`.
@MainActor
protocol PasteKeyCodeResolving: AnyObject {
    func resolvePasteVirtualKeyCode() -> CGKeyCode
}

/// Performs a target app's native `Edit → Paste` Accessibility menu action (zero synthetic `CGEvent`s).
protocol MenuPasteActionPerforming: AnyObject, Sendable {
    func canPerformPaste(forProcessIdentifier pid: pid_t) -> Bool
    func performPaste(forProcessIdentifier pid: pid_t) -> Bool
}

extension MenuPasteActionPerforming {
    func canPerformPaste(forProcessIdentifier pid: pid_t) -> Bool {
        true
    }
}

/// Live Accessibility menu-bar performer that invokes `Edit → Paste` via `kAXPressAction`
/// without emitting any keyboard `CGEvent`s (silent for Klack, works natively in Electron/Chromium apps).
final class LiveMenuPasteActionPerformer: MenuPasteActionPerforming {
    private static let messagingTimeoutSeconds: Float = LiveTextInsertionEnvironmentChecker.axMessagingTimeoutSeconds
    private static let commandOnlyModifiers: Int = 0

    func canPerformPaste(forProcessIdentifier pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return findPasteMenuItem(forProcessIdentifier: pid, requireEnabled: false) != nil
    }

    func performPaste(forProcessIdentifier pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        guard let pasteItem = findPasteMenuItem(forProcessIdentifier: pid, requireEnabled: true) else {
            return false
        }
        AXUIElementSetMessagingTimeout(pasteItem, Self.messagingTimeoutSeconds)
        let error = AXUIElementPerformAction(pasteItem, kAXPressAction as CFString)
        return error == .success
    }

    private func findPasteMenuItem(forProcessIdentifier pid: pid_t, requireEnabled: Bool) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, Self.messagingTimeoutSeconds)

        guard let menuBar = copyAXElementAttribute(kAXMenuBarAttribute as CFString, from: appElement) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(menuBar, Self.messagingTimeoutSeconds)

        let menuBarItems = copyChildren(of: menuBar)

        // First pass: prefer the menu titled "Edit".
        for barItem in menuBarItems {
            AXUIElementSetMessagingTimeout(barItem, Self.messagingTimeoutSeconds)
            guard let title = copyStringAttribute(kAXTitleAttribute as CFString, from: barItem),
                  title.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare("Edit") == .orderedSame else {
                continue
            }
            for menu in candidateMenus(under: barItem) {
                if let match = findPasteMenuItem(
                    in: menu,
                    requireEnabled: requireEnabled,
                    allowTitleMatch: true
                ) {
                    return match
                }
            }
        }

        // Second pass: localized fallback matching ⌘V (Command modifier only) across the menu bar.
        for barItem in menuBarItems {
            AXUIElementSetMessagingTimeout(barItem, Self.messagingTimeoutSeconds)
            for menu in candidateMenus(under: barItem) {
                if let match = findPasteMenuItem(
                    in: menu,
                    requireEnabled: requireEnabled,
                    allowTitleMatch: false
                ) {
                    return match
                }
            }
        }

        return nil
    }

    private func candidateMenus(under barItem: AXUIElement) -> [AXUIElement] {
        let children = copyChildren(of: barItem)
        let menus = children.filter { child in
            copyStringAttribute(kAXRoleAttribute as CFString, from: child) == (kAXMenuRole as String)
        }
        return menus.isEmpty ? children : menus
    }

    private func findPasteMenuItem(
        in menu: AXUIElement,
        requireEnabled: Bool,
        allowTitleMatch: Bool
    ) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(menu, Self.messagingTimeoutSeconds)
        let items = copyChildren(of: menu)

        if allowTitleMatch {
            for item in items {
                AXUIElementSetMessagingTimeout(item, Self.messagingTimeoutSeconds)
                guard let title = copyStringAttribute(kAXTitleAttribute as CFString, from: item),
                      title.trimmingCharacters(in: .whitespacesAndNewlines)
                        .caseInsensitiveCompare("Paste") == .orderedSame else {
                    continue
                }
                if !requireEnabled || isMenuItemEnabled(item) {
                    return item
                }
            }
        }

        for item in items {
            AXUIElementSetMessagingTimeout(item, Self.messagingTimeoutSeconds)
            guard let cmdChar = copyStringAttribute(kAXMenuItemCmdCharAttribute as CFString, from: item),
                  cmdChar.caseInsensitiveCompare("V") == .orderedSame,
                  isCommandOnlyShortcut(item) else {
                continue
            }
            if !requireEnabled || isMenuItemEnabled(item) {
                return item
            }
        }

        return nil
    }

    private func isCommandOnlyShortcut(_ item: AXUIElement) -> Bool {
        var rawModifiers: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(
            item,
            kAXMenuItemCmdModifiersAttribute as CFString,
            &rawModifiers
        )
        if error == .attributeUnsupported || error == .noValue {
            return true
        }
        guard error == .success, let number = rawModifiers as? NSNumber else {
            return false
        }
        return number.intValue == Self.commandOnlyModifiers
    }

    private func isMenuItemEnabled(_ item: AXUIElement) -> Bool {
        var rawEnabled: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &rawEnabled)
        if error == .attributeUnsupported || error == .noValue {
            return true
        }
        guard error == .success, let number = rawEnabled as? NSNumber else {
            return false
        }
        return number.boolValue
    }

    private func copyAXElementAttribute(_ attribute: CFString, from element: AXUIElement) -> AXUIElement? {
        var rawValue: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &rawValue)
        guard error == .success,
              let rawValue,
              CFGetTypeID(rawValue) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(rawValue, to: AXUIElement.self)
    }

    private func copyChildren(of element: AXUIElement) -> [AXUIElement] {
        var rawValue: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &rawValue)
        guard error == .success, let array = rawValue as? [AnyObject] else {
            return []
        }
        return array.compactMap { candidate in
            guard CFGetTypeID(candidate) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(candidate, to: AXUIElement.self)
        }
    }

    private func copyStringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var rawValue: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &rawValue)
        guard error == .success, let stringValue = rawValue as? String else {
            return nil
        }
        return stringValue
    }
}

/// Posts a synthetic `⌘V` keyboard shortcut event pair.
@MainActor
protocol PasteEventPosting: AnyObject {
    func postPasteShortcut(virtualKeyCode: CGKeyCode, userData: Int64) -> Bool
}

/// Posts synthetic Backspace (`kVK_Delete`) and Unicode keystroke events for live incremental cursor typing.
@MainActor
protocol LiveDeltaSending: AnyObject {
    func postBackspace(count: Int, userData: Int64) -> Bool
    func postUnicodeString(_ string: String, userData: Int64) -> Bool
}

/// Live macOS Accessibility, PostEvent, and Secure Event Input checker.
@MainActor
final class LiveTextInsertionEnvironmentChecker: TextInsertionEnvironmentChecking {
    fileprivate nonisolated static let axMessagingTimeoutSeconds: Float = 0.20

    fileprivate nonisolated static let nonEditableRoles: Set<String> = [
        kAXButtonRole as String,
        kAXCheckBoxRole as String,
        kAXRadioButtonRole as String,
        kAXSliderRole as String,
        kAXMenuItemRole as String,
        kAXMenuRole as String,
        kAXToolbarRole as String,
        kAXTabGroupRole as String
    ]

    func isAccessibilityTrusted() -> Bool {
        if #available(macOS 27.3, *) {
            let options = [
                kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications
            ] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        } else {
            return AXIsProcessTrusted()
        }
    }

    func isPostEventAuthorized() -> Bool {
        CGPreflightPostEventAccess()
    }

    func isSecureEventInputEnabled() -> Bool {
        IsSecureEventInputEnabled()
    }

    func inspectFocusedElement() async -> FocusedElementCheckResult {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return Self.inspectFocusedElementOffMainActor()
        }
        return await Task.detached(priority: .userInitiated) {
            Self.inspectFocusedElementOffMainActor()
        }.value
    }

    private nonisolated static func inspectFocusedElementOffMainActor() -> FocusedElementCheckResult {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, axMessagingTimeoutSeconds)

        var focusedValue: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )

        switch error {
        case .apiDisabled:
            return .accessibilityDenied
        case .noValue:
            return .noFocusedElement
        case .cannotComplete:
            return .editableOrAllowed
        case .success:
            break
        default:
            return .editableOrAllowed
        }

        guard let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return .noFocusedElement
        }

        let focusedElement = unsafeDowncast(focusedValue, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(focusedElement, axMessagingTimeoutSeconds)

        if let subrole = copyStringAttribute(kAXSubroleAttribute as CFString, from: focusedElement),
           subrole == (kAXSecureTextFieldSubrole as String) {
            return .securePasswordField
        }

        if let role = copyStringAttribute(kAXRoleAttribute as CFString, from: focusedElement) {
            if role == (kAXSecureTextFieldSubrole as String) {
                return .securePasswordField
            }
            if nonEditableRoles.contains(role) {
                return .nonEditableElement
            }
        }

        return .editableOrAllowed
    }

    private nonisolated static func copyStringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard error == .success, let stringValue = value as? String else {
            return nil
        }
        return stringValue
    }
}

/// Live macOS Accessibility element driver performing direct zero-keystroke text mutations.
final class LiveAXTextDriver: AXTextDriving {
    private static let messagingTimeoutSeconds: Float = LiveTextInsertionEnvironmentChecker.axMessagingTimeoutSeconds

    func copyFocusedElement() -> AXDriverResult<any AXElementHandle> {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, Self.messagingTimeoutSeconds)
        return copyFocusedElement(from: systemWide)
    }

    func copyFocusedElement(forProcessIdentifier pid: pid_t) -> AXDriverResult<any AXElementHandle> {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, Self.messagingTimeoutSeconds)
        return copyFocusedElement(from: appElement)
    }

    func copyPID(of handle: any AXElementHandle) -> pid_t? {
        guard let element = unwrap(handle) else { return nil }
        var pid: pid_t = 0
        let error = AXUIElementGetPid(element, &pid)
        guard error == .success, pid > 0 else { return nil }
        return pid
    }

    func inspectElement(_ handle: any AXElementHandle, includeValue: Bool) -> AXDriverResult<AXElementInspection> {
        guard let element = unwrap(handle) else { return .failure(.invalidUIElement) }
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeoutSeconds)

        var roleValue: CFTypeRef?
        let roleError = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
        if roleError == .invalidUIElement || roleError == .apiDisabled {
            return .failure(roleError)
        }
        let role = (roleError == .success) ? (roleValue as? String) : nil

        let subrole = copyStringAttribute(kAXSubroleAttribute as CFString, from: element)
        let secureSubrole = kAXSecureTextFieldSubrole as String
        let isSecure = subrole == secureSubrole || role == secureSubrole
        let isNonEditable = role.map { LiveTextInsertionEnvironmentChecker.nonEditableRoles.contains($0) } ?? false

        let isSelectedTextSettable = isAttributeSettable(kAXSelectedTextAttribute as CFString, on: element)
        let isValueSettable = isAttributeSettable(kAXValueAttribute as CFString, on: element)
        let isSelectedTextRangeSettable = isAttributeSettable(kAXSelectedTextRangeAttribute as CFString, on: element)

        let selectedRange: UTF16TextRange?
        if case .success(let range) = copySelectedRange(of: handle) {
            selectedRange = range
        } else {
            selectedRange = nil
        }

        let value: String?
        let currentValueLength: Int?
        let isValueReadable: Bool

        if includeValue {
            if case .success(let str) = copyValue(of: handle) {
                value = str
                currentValueLength = str.utf16.count
                isValueReadable = true
            } else {
                value = nil
                currentValueLength = copyIntAttribute(kAXNumberOfCharactersAttribute as CFString, from: element)
                isValueReadable = currentValueLength != nil
            }
        } else {
            value = nil
            if let charCount = copyIntAttribute(kAXNumberOfCharactersAttribute as CFString, from: element) {
                currentValueLength = charCount
                isValueReadable = true
            } else if isValueSettable, case .success(let str) = copyValue(of: handle) {
                currentValueLength = str.utf16.count
                isValueReadable = true
            } else {
                currentValueLength = nil
                isValueReadable = false
            }
        }

        return .success(
            AXElementInspection(
                role: role,
                subrole: subrole,
                isSecure: isSecure,
                isNonEditable: isNonEditable,
                isSelectedTextSettable: isSelectedTextSettable,
                isValueSettable: isValueSettable,
                isValueReadable: isValueReadable,
                isSelectedTextRangeSettable: isSelectedTextRangeSettable,
                selectedRange: selectedRange,
                currentValueLength: currentValueLength,
                value: value
            )
        )
    }

    func copyValue(of handle: any AXElementHandle) -> AXDriverResult<String> {
        guard let element = unwrap(handle) else { return .failure(.invalidUIElement) }
        var rawValue: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &rawValue)
        guard error == .success else { return .failure(error) }
        guard let stringValue = rawValue as? String else { return .failure(.noValue) }
        return .success(stringValue)
    }

    func copySelectedRange(of handle: any AXElementHandle) -> AXDriverResult<UTF16TextRange> {
        guard let element = unwrap(handle) else { return .failure(.invalidUIElement) }
        var rawValue: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rawValue)
        guard error == .success else { return .failure(error) }
        guard let rawValue, CFGetTypeID(rawValue) == AXValueGetTypeID() else {
            return .failure(.noValue)
        }
        let axValue = unsafeDowncast(rawValue, to: AXValue.self)
        var cfRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(axValue, .cfRange, &cfRange),
              cfRange.location >= 0,
              cfRange.length >= 0 else {
            return .failure(.illegalArgument)
        }
        return .success(UTF16TextRange(location: cfRange.location, length: cfRange.length))
    }

    func setSelectedRange(_ range: UTF16TextRange, on handle: any AXElementHandle) -> AXError {
        guard let element = unwrap(handle) else { return .invalidUIElement }
        var cfRange = CFRange(location: max(0, range.location), length: max(0, range.length))
        guard let axValue = AXValueCreate(.cfRange, &cfRange) else {
            return .illegalArgument
        }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axValue)
    }

    func setSelectedText(_ text: String, on handle: any AXElementHandle) -> AXError {
        guard let element = unwrap(handle) else { return .invalidUIElement }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
    }

    func setValue(_ value: String, on handle: any AXElementHandle) -> AXError {
        guard let element = unwrap(handle) else { return .invalidUIElement }
        return AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString)
    }

    private func copyFocusedElement(from container: AXUIElement) -> AXDriverResult<any AXElementHandle> {
        var focusedValue: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(
            container,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )
        guard error == .success else { return .failure(error) }
        guard let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return .failure(.noValue)
        }
        let element = unsafeDowncast(focusedValue, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeoutSeconds)
        return .success(LiveAXElementHandle(element))
    }

    private func unwrap(_ handle: any AXElementHandle) -> AXUIElement? {
        (handle as? LiveAXElementHandle)?.element
    }

    private func isAttributeSettable(_ attribute: CFString, on element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        let error = AXUIElementIsAttributeSettable(element, attribute, &settable)
        return error == .success && settable.boolValue
    }

    private func copyStringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard error == .success, let stringValue = value as? String else {
            return nil
        }
        return stringValue
    }

    private func copyIntAttribute(_ attribute: CFString, from element: AXUIElement) -> Int? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard error == .success, let number = value as? NSNumber else {
            return nil
        }
        return number.intValue
    }
}

/// Live `NSWorkspace.shared.frontmostApplication` provider.
@MainActor
final class LiveFrontmostApplicationProvider: FrontmostApplicationProviding {
    func frontmostApplication() -> TargetAppSnapshot? {
        guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated else {
            return nil
        }
        return TargetAppSnapshot(
            processIdentifier: app.processIdentifier,
            bundleIdentifier: app.bundleIdentifier,
            localizedName: app.localizedName
        )
    }
}

/// Live `NSPasteboard.general` adapter implementing eager snapshot, transient/persistent writes, and restoration.
@MainActor
final class LivePasteboardAdapter: PasteboardAccessing {
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")

    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    var changeCount: Int {
        pasteboard.changeCount
    }

    func captureSnapshot(maxTotalBytes: Int) -> PasteboardSnapshot {
        let capturedChangeCount = pasteboard.changeCount
        let items = pasteboard.pasteboardItems ?? []
        var capturedItems: [PasteboardItemSnapshot] = []
        var totalBytes = 0

        for item in items {
            var representations: [PasteboardRepresentation] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { continue }
                let (newTotal, overflow) = totalBytes.addingReportingOverflow(data.count)
                guard !overflow, newTotal <= maxTotalBytes else { continue }
                totalBytes = newTotal
                representations.append(PasteboardRepresentation(type: type, data: data))
            }
            if !representations.isEmpty {
                capturedItems.append(PasteboardItemSnapshot(representations: representations))
            }
        }

        return PasteboardSnapshot(changeCount: capturedChangeCount, items: capturedItems)
    }

    func writeTransientString(_ string: String) -> Bool {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        guard item.setString(string, forType: .string),
              item.setData(Data(), forType: Self.transientType),
              item.setData(Data(), forType: Self.autoGeneratedType) else {
            return false
        }
        guard pasteboard.writeObjects([item]) else {
            return false
        }
        return pasteboard.string(forType: .string) == string
    }

    func writePersistentString(_ string: String) -> Bool {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        guard item.setString(string, forType: .string) else {
            return false
        }
        guard pasteboard.writeObjects([item]) else {
            return false
        }
        return pasteboard.string(forType: .string) == string
    }

    @discardableResult
    func restoreSnapshot(_ snapshot: PasteboardSnapshot) -> Bool {
        pasteboard.clearContents()
        if snapshot.items.isEmpty {
            return true
        }

        let restoredItems: [NSPasteboardItem] = snapshot.items.compactMap { itemSnapshot in
            let item = NSPasteboardItem()
            var wroteAny = false
            for rep in itemSnapshot.representations {
                if item.setData(rep.data, forType: rep.type) {
                    wroteAny = true
                }
            }
            return wroteAny ? item : nil
        }

        if restoredItems.isEmpty {
            return true
        }
        return pasteboard.writeObjects(restoredItems)
    }
}

/// Resolves the virtual key code for `'v'` in the active keyboard layout (falling back to ANSI `'v'`).
@MainActor
final class LivePasteKeyCodeResolver: PasteKeyCodeResolving {
    private static let ansiVKeyCode = CGKeyCode(kVK_ANSI_V)

    func resolvePasteVirtualKeyCode() -> CGKeyCode {
        if let currentSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let keyCode = virtualKeyCode(for: "v", in: currentSource) {
            return keyCode
        }

        if let asciiSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let keyCode = virtualKeyCode(for: "v", in: asciiSource) {
            return keyCode
        }

        return Self.ansiVKeyCode
    }

    private func virtualKeyCode(for targetCharacter: String, in inputSource: TISInputSource) -> CGKeyCode? {
        guard let rawPointer = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }

        let layoutData = Unmanaged<CFData>.fromOpaque(rawPointer).takeUnretainedValue()
        let dataLength = CFDataGetLength(layoutData)
        guard dataLength >= MemoryLayout<UCKeyboardLayout>.size,
              let bytePointer = CFDataGetBytePtr(layoutData) else {
            return nil
        }

        let keyboardType = UInt32(LMGetKbdType())
        var characters = [UniChar](repeating: 0, count: 4)

        return bytePointer.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layoutPointer in
            for virtualKeyCode: UInt16 in 0..<128 {
                var deadKeyState: UInt32 = 0
                var actualLength = 0
                let status = UCKeyTranslate(
                    layoutPointer,
                    virtualKeyCode,
                    UInt16(kUCKeyActionDisplay),
                    0,
                    keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask),
                    &deadKeyState,
                    characters.count,
                    &actualLength,
                    &characters
                )

                guard status == noErr, actualLength > 0 else { continue }
                let translated = String(utf16CodeUnits: characters, count: actualLength).lowercased()
                if translated == targetCharacter {
                    return CGKeyCode(virtualKeyCode)
                }
            }
            return nil
        }
    }
}

/// Posts isolated `⌘V` key events via `CGEventSource(stateID: .privateState)`.
@MainActor
final class LivePasteEventPoster: PasteEventPosting {
    func postPasteShortcut(virtualKeyCode: CGKeyCode, userData: Int64) -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: virtualKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: virtualKeyCode, keyDown: false) else {
            return false
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.setIntegerValueField(.eventSourceUserData, value: userData)
        keyUp.setIntegerValueField(.eventSourceUserData, value: userData)

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }
}

/// Posts synthetic `kVK_Delete` (`0x33`) and `CGEventKeyboardSetUnicodeString` events via `.privateState`.
@MainActor
final class LiveDeltaSender: LiveDeltaSending {
    static let maxUnicodeChunkUTF16Units: Int = 16

    func postBackspace(count: Int, userData: Int64) -> Bool {
        guard count > 0 else { return true }
        guard let source = CGEventSource(stateID: .privateState) else {
            return false
        }

        let deleteKeyCode = CGKeyCode(kVK_Delete) // 0x33
        for _ in 0..<count {
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: deleteKeyCode, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: deleteKeyCode, keyDown: false) else {
                return false
            }
            keyDown.flags = []
            keyUp.flags = []
            keyDown.setIntegerValueField(.eventSourceUserData, value: userData)
            keyUp.setIntegerValueField(.eventSourceUserData, value: userData)

            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }
        return true
    }

    func postUnicodeString(_ string: String, userData: Int64) -> Bool {
        guard !string.isEmpty else { return true }
        let chunks = TextInsertionService.chunkUTF16Safe(string, maxCodeUnits: Self.maxUnicodeChunkUTF16Units)
        guard let source = CGEventSource(stateID: .privateState) else {
            return false
        }

        for chunk in chunks {
            let utf16Units = Array(chunk.utf16)
            guard !utf16Units.isEmpty else { continue }
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return false
            }

            keyDown.flags = []
            keyUp.flags = []
            keyDown.setIntegerValueField(.eventSourceUserData, value: userData)
            keyUp.setIntegerValueField(.eventSourceUserData, value: userData)

            utf16Units.withUnsafeBufferPointer { buffer in
                guard let baseAddress = buffer.baseAddress else { return }
                keyDown.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: baseAddress)
                keyUp.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: baseAddress)
            }

            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }

        return true
    }
}

/// Inserts transcribed text into the target app, locking onto the original focused `AXUIElement`
/// and preferring direct Accessibility API text mutations (zero synthetic keystrokes, silent for
/// keyboard-sound apps like Klack). Falls back to transient pasteboard + layout-aware `⌘V`
/// with `changeCount`-guarded clipboard restoration ONLY when direct AX write is unavailable
/// AND the original target app is still frontmost.
@MainActor
final class TextInsertionService: TextInserting {
    /// Magic user-data tag (`"HUSH"`) attached to synthetic fallback `CGEvent`s so hotkey monitors ignore them.
    static let syntheticPasteUserData: Int64 = 0x4855_5348
    /// Maximum total memory (64 MB) eagerly captured from the pasteboard prior to transient paste.
    static let maxSnapshotBytes: Int = 64 * 1024 * 1024
    /// Maximum UTF-16 code units per fallback `CGEventKeyboardSetUnicodeString` call.
    static let maxLiveUnicodeChunkUTF16Units: Int = 16
    /// Character threshold above which non-AX fallback `applyIncrementalDelta` switches to transient `⌘V`.
    static let liveTypingPasteFallbackThreshold: Int = 80

    private struct PendingRestore {
        let token: UUID
        let expectedChangeCount: Int
        let snapshot: PasteboardSnapshot
    }

    private struct LockedTarget {
        let snapshot: TargetElementSnapshot
        let handle: any AXElementHandle
        var mutationState: AXMutationState
        var isInvalidated: Bool
        var hasPerformedDirectAXWrite: Bool
        var directAXBroken: Bool
    }

    private struct AXMutationAttemptOutcome: Sendable {
        let result: AXTextMutationResult
        let updatedState: AXMutationState
        let silentNoOp: Bool
        let spanDiverged: Bool
        let directAXBroken: Bool
    }

    private let environmentChecker: any TextInsertionEnvironmentChecking
    private let frontmostAppProvider: any FrontmostApplicationProviding
    private let pasteboard: any PasteboardAccessing
    private let keyCodeResolver: any PasteKeyCodeResolving
    private let pasteEventPoster: any PasteEventPosting
    private let liveDeltaSender: any LiveDeltaSending
    private let axDriver: any AXTextDriving
    private let menuPastePerformer: any MenuPasteActionPerforming
    private let restoreGraceDuration: Duration

    private var pendingRestore: PendingRestore?
    private var pendingRestoreTask: Task<Void, Never>?
    private var lockedTarget: LockedTarget?

    private(set) var lastUsedDirectAXWrite: Bool = false
    private(set) var lastUsedMenuPasteAction: Bool = false

    var lockedTargetElement: TargetElementSnapshot? {
        guard let lockedTarget, !lockedTarget.isInvalidated else { return nil }
        return lockedTarget.snapshot
    }

    init(
        environmentChecker: any TextInsertionEnvironmentChecking = LiveTextInsertionEnvironmentChecker(),
        frontmostAppProvider: any FrontmostApplicationProviding = LiveFrontmostApplicationProvider(),
        pasteboard: any PasteboardAccessing = LivePasteboardAdapter(),
        keyCodeResolver: any PasteKeyCodeResolving = LivePasteKeyCodeResolver(),
        pasteEventPoster: any PasteEventPosting = LivePasteEventPoster(),
        restoreGraceDuration: Duration = .milliseconds(250),
        liveDeltaSender: any LiveDeltaSending = LiveDeltaSender(),
        axDriver: any AXTextDriving = LiveAXTextDriver(),
        menuPastePerformer: any MenuPasteActionPerforming = LiveMenuPasteActionPerformer()
    ) {
        self.environmentChecker = environmentChecker
        self.frontmostAppProvider = frontmostAppProvider
        self.pasteboard = pasteboard
        self.keyCodeResolver = keyCodeResolver
        self.pasteEventPoster = pasteEventPoster
        self.restoreGraceDuration = restoreGraceDuration
        self.liveDeltaSender = liveDeltaSender
        self.axDriver = axDriver
        self.menuPastePerformer = menuPastePerformer
    }

    func captureTargetApp() -> TargetAppSnapshot? {
        captureTargetElement()?.app
    }

    @discardableResult
    func captureTargetElement() -> TargetElementSnapshot? {
        lockedTarget = nil
        lastUsedDirectAXWrite = false
        lastUsedMenuPasteAction = false

        guard let app = frontmostAppProvider.frontmostApplication() else {
            return nil
        }

        guard environmentChecker.isAccessibilityTrusted() else {
            return TargetElementSnapshot(app: app)
        }

        guard let handle = resolveInitialFocusedElement(for: app.processIdentifier) else {
            return TargetElementSnapshot(app: app)
        }

        let inspection: AXElementInspection
        switch axDriver.inspectElement(handle, includeValue: false) {
        case .success(let info):
            inspection = info
        case .failure:
            return TargetElementSnapshot(app: app)
        }

        let snapshot = TargetElementSnapshot(
            app: app,
            role: inspection.role,
            subrole: inspection.subrole,
            isSecure: inspection.isSecure,
            isNonEditable: inspection.isNonEditable,
            supportsSelectedTextWrite: inspection.isSelectedTextSettable,
            supportsValueWrite: inspection.isValueSettable && inspection.isValueReadable,
            initialSelectedRange: inspection.selectedRange,
            initialValueLength: inspection.currentValueLength
        )

        let mutationState = AXMutationState(
            insertionStartUTF16: inspection.selectedRange?.location,
            pendingInitialReplaceLength: inspection.selectedRange?.length ?? 0,
            writtenText: "",
            lastKnownValueLength: inspection.currentValueLength,
            usedSelectedTextStrategy: false
        )

        lockedTarget = LockedTarget(
            snapshot: snapshot,
            handle: handle,
            mutationState: mutationState,
            isInvalidated: false,
            hasPerformedDirectAXWrite: false,
            directAXBroken: false
        )

        return snapshot
    }

    func clearLockedTarget() {
        lockedTarget = nil
    }

    @discardableResult
    func copyTextPermanently(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        pendingRestoreTask?.cancel()
        pendingRestoreTask = nil
        pendingRestore = nil
        return pasteboard.writePersistentString(text)
    }

    func verifyCommittedSpanIntact(
        _ expectedText: String,
        expectedTarget: TargetAppSnapshot?
    ) async -> Bool? {
        guard environmentChecker.isAccessibilityTrusted(),
              let locked = matchingLockedTarget(for: expectedTarget),
              !locked.isInvalidated,
              !locked.snapshot.isSecure else {
            return nil
        }

        let targetPID = locked.snapshot.app.processIdentifier
        let elementID = locked.snapshot.elementID
        let handle = locked.handle
        let trackedStart = locked.mutationState.insertionStartUTF16
        let driver = axDriver

        enum SpanCheckResult: Sendable {
            case intact
            case diverged
            case unreadable
            case invalidated
        }

        let checkClosure: @Sendable () -> SpanCheckResult = {
            let inspection: AXElementInspection
            switch driver.inspectElement(handle, includeValue: true) {
            case .success(let info):
                inspection = info
            case .failure(.invalidUIElement):
                return .invalidated
            case .failure:
                return .unreadable
            }

            guard !inspection.isSecure, let currentValue = inspection.value else {
                return .unreadable
            }
            guard !expectedText.isEmpty else {
                return .intact
            }

            let normalizedValue = Self.normalizeForSpanComparison(currentValue)
            let normalizedExpected = Self.normalizeForSpanComparison(expectedText)
            let nsValue = normalizedValue as NSString
            let expectedUTF16Len = normalizedExpected.utf16.count
            if let trackedStart,
               trackedStart >= 0,
               trackedStart + expectedUTF16Len <= nsValue.length {
                let slice = nsValue.substring(with: NSRange(location: trackedStart, length: expectedUTF16Len))
                if slice == normalizedExpected {
                    return .intact
                }
            }

            if Self.findNearestUTF16Occurrence(
                of: normalizedExpected,
                in: nsValue,
                near: trackedStart ?? 0
            ) != nil {
                return .intact
            }

            return .diverged
        }

        let checkResult: SpanCheckResult
        if Self.isSelfProcess(targetPID) {
            checkResult = checkClosure()
        } else {
            checkResult = await Task.detached(priority: .userInitiated, operation: checkClosure).value
        }

        switch checkResult {
        case .intact:
            return true
        case .diverged:
            return false
        case .unreadable:
            return nil
        case .invalidated:
            markLockedTargetInvalidated(elementID: elementID)
            return nil
        }
    }

    func insert(_ text: String, expectedTarget: TargetAppSnapshot?) async -> TextInsertionOutcome {
        await insert(text, expectedTarget: expectedTarget, persistClipboard: false)
    }

    func insert(_ text: String, expectedTarget: TargetAppSnapshot?, persistClipboard: Bool) async -> TextInsertionOutcome {
        flushPendingRestore()

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failed(.emptyText)
        }

        if environmentChecker.isSecureEventInputEnabled() {
            return .failed(.secureEventInputActive)
        }

        if !environmentChecker.isAccessibilityTrusted() {
            return handleAccessibilityDeniedForInsert(text, expectedTarget: expectedTarget)
        }

        // 1. Prefer writing directly to the retained/locked original AXUIElement (zero keystrokes,
        //    works even if the user clicked another field or switched to a different app!).
        if let locked = matchingLockedTarget(for: expectedTarget) {
            if locked.snapshot.isSecure {
                return .failed(.securePasswordField)
            }
            if locked.snapshot.isNonEditable {
                return .failed(.nonEditableElement)
            }
            if locked.isInvalidated {
                return invalidatedLockedTargetFailure(for: locked.snapshot.app)
            }

            if !locked.directAXBroken {
                let axOutcome = await performDirectAXMutationOnLockedTarget(
                    eraseCount: 0,
                    insertText: text,
                    locked: locked
                )

                switch axOutcome.result {
                case .success:
                    lastUsedDirectAXWrite = true
                    lastUsedMenuPasteAction = false
                    return .pasted
                case .secureField:
                    return .failed(.securePasswordField)
                case .permissionDenied:
                    return copyPersistentlyToClipboard(text, fallbackReason: .accessibilityDenied)
                case .invalidElement:
                    markLockedTargetInvalidated(elementID: locked.snapshot.elementID)
                    return invalidatedLockedTargetFailure(for: locked.snapshot.app)
                case .unsupported, .failed:
                    // Fall through ONLY to frontmost-guarded clipboard fallback below.
                    break
                }
            }
        }

        // 2. No writable locked element succeeded — verify original target app is STILL frontmost
        //    before querying newly focused elements or touching the clipboard/event tap.
        guard let currentFrontmost = frontmostAppProvider.frontmostApplication() else {
            return .failed(.targetAppUnavailable)
        }

        if let expectedTarget, expectedTarget.processIdentifier != currentFrontmost.processIdentifier {
            return .failed(.focusChanged)
        }

        // 3. Respect focused element safety checks (secure fields, non-editable elements, missing focus).
        switch await environmentChecker.inspectFocusedElement() {
        case .editableOrAllowed:
            break
        case .accessibilityDenied:
            return copyPersistentlyToClipboard(text, fallbackReason: .accessibilityDenied)
        case .securePasswordField:
            return .failed(.securePasswordField)
        case .noFocusedElement:
            return .failed(.noFocusedElement)
        case .nonEditableElement:
            return .failed(.nonEditableElement)
        }

        // 4. If we didn't have a locked target yet, try direct AX write on the current app's
        //    focused element before falling back to menu-bar Edit → Paste / transient ⌘V (zero Klack!).
        if matchingLockedTarget(for: expectedTarget) == nil {
            let directAttempt = await attemptDirectAXInsertOnCurrentFocus(
                text: text,
                expectedPID: expectedTarget?.processIdentifier ?? currentFrontmost.processIdentifier
            )
            switch directAttempt {
            case .success:
                lastUsedDirectAXWrite = true
                lastUsedMenuPasteAction = false
                return .pasted
            case .secureField:
                return .failed(.securePasswordField)
            case .permissionDenied:
                return copyPersistentlyToClipboard(text, fallbackReason: .accessibilityDenied)
            case .invalidElement, .unsupported, .failed, nil:
                break
            }
        }

        // 5. Direct AX write unavailable AND original app is verified frontmost ->
        //    prefer zero-Klack `Edit → Paste` menu action, falling back to transient ⌘V.
        let targetPID = currentFrontmost.processIdentifier
        if !environmentChecker.isPostEventAuthorized() {
            let performer = menuPastePerformer
            let canMenuPaste: Bool
            if Self.isSelfProcess(targetPID) {
                canMenuPaste = performer.canPerformPaste(forProcessIdentifier: targetPID)
            } else {
                canMenuPaste = await Task.detached(priority: .userInitiated) {
                    performer.canPerformPaste(forProcessIdentifier: targetPID)
                }.value
            }
            guard canMenuPaste else {
                return copyPersistentlyToClipboard(text, fallbackReason: .postEventDenied)
            }
        }

        lastUsedDirectAXWrite = false
        return await performTransientClipboardPaste(text, targetPID: targetPID, persistClipboard: persistClipboard)
    }

    func canTypeLiveAtCursor(expectedTarget: TargetAppSnapshot?) async -> Bool {
        guard !environmentChecker.isSecureEventInputEnabled(),
              environmentChecker.isAccessibilityTrusted() else {
            return false
        }

        // Prefer locked target element capability check: works with zero synthetic keystrokes
        // even if PostEvent permission is absent or the user switched focus away.
        if let locked = matchingLockedTarget(for: expectedTarget) {
            if locked.isInvalidated || locked.snapshot.isSecure || locked.snapshot.isNonEditable {
                return false
            }

            if !locked.directAXBroken {
                let targetPID = locked.snapshot.app.processIdentifier
                let elementID = locked.snapshot.elementID
                let handle = locked.handle
                let driver = axDriver
                let inspectionResult: AXDriverResult<AXElementInspection>
                if Self.isSelfProcess(targetPID) {
                    inspectionResult = driver.inspectElement(handle, includeValue: false)
                } else {
                    inspectionResult = await Task.detached(priority: .userInitiated) {
                        driver.inspectElement(handle, includeValue: false)
                    }.value
                }

                switch inspectionResult {
                case .success(let inspection):
                    if inspection.isSecure || inspection.isNonEditable {
                        return false
                    }
                    let supportsDirectAX = inspection.isSelectedTextSettable
                        || (inspection.isValueSettable && inspection.isValueReadable)
                    if supportsDirectAX {
                        return !environmentChecker.isSecureEventInputEnabled()
                            && environmentChecker.isAccessibilityTrusted()
                    }
                case .failure(.invalidUIElement):
                    markLockedTargetInvalidated(elementID: elementID)
                    return false
                case .failure(.apiDisabled):
                    return false
                case .failure:
                    break
                }
            }
        }

        // Fallback: legacy CGEvent live typing requires frontmost match + PostEvent permission.
        guard isTargetAndBasicPermissionsValid(expectedTarget: expectedTarget) else {
            return false
        }

        let elementStatus = await environmentChecker.inspectFocusedElement()
        guard elementStatus == .editableOrAllowed else {
            return false
        }

        return isTargetAndBasicPermissionsValid(expectedTarget: expectedTarget)
    }

    func applyIncrementalDelta(
        eraseCount: Int,
        insertText: String,
        expectedTarget: TargetAppSnapshot?
    ) async -> Bool {
        let safeEraseCount = max(0, eraseCount)
        if safeEraseCount == 0 && insertText.isEmpty {
            return true
        }

        guard !environmentChecker.isSecureEventInputEnabled(),
              environmentChecker.isAccessibilityTrusted() else {
            return false
        }

        // 1. Direct zero-keystroke mutation on the locked original AXUIElement (handles newlines,
        //    long text, emojis, and mid-dictation focus/app switches without touching clipboard or Klack!).
        var lockedDirectAXFailed = false
        if let locked = matchingLockedTarget(for: expectedTarget) {
            if locked.snapshot.isSecure || locked.snapshot.isNonEditable || locked.isInvalidated {
                return false
            }

            if locked.directAXBroken {
                lockedDirectAXFailed = true
            } else {
                let axOutcome = await performDirectAXMutationOnLockedTarget(
                    eraseCount: safeEraseCount,
                    insertText: insertText,
                    locked: locked
                )

                switch axOutcome.result {
                case .success:
                    lastUsedDirectAXWrite = true
                    lastUsedMenuPasteAction = false
                    return true
                case .secureField, .permissionDenied:
                    return false
                case .invalidElement:
                    markLockedTargetInvalidated(elementID: locked.snapshot.elementID)
                    return false
                case .unsupported, .failed:
                    if axOutcome.spanDiverged {
                        return false
                    }
                    lockedDirectAXFailed = true
                }
            }
        }

        // 1b. Locked target's direct AX write is broken/unsupported (e.g., Electron/Antigravity/Chromium):
        //     fall through to legacy CGEvent live typing (guarded strictly by frontmost app + PostEvent)
        //     so live word-by-word dictation works reliably inside Antigravity just like before.

        // 2. Fallback: legacy CGEvent / transient paste path (strictly guarded by frontmost app + PostEvent).
        guard await canTypeLegacyLiveAtCursor(expectedTarget: expectedTarget) else {
            return false
        }

        lastUsedDirectAXWrite = false
        lastUsedMenuPasteAction = false

        if safeEraseCount > 0 {
            guard liveDeltaSender.postBackspace(
                count: safeEraseCount,
                userData: Self.syntheticPasteUserData
            ) else {
                return false
            }
        }

        guard !insertText.isEmpty else {
            return true
        }

        if insertText.contains("\n") || insertText.count > Self.liveTypingPasteFallbackThreshold {
            let targetPID = expectedTarget?.processIdentifier ?? frontmostAppProvider.frontmostApplication()?.processIdentifier
            return await pasteTransientForLiveDelta(insertText, targetPID: targetPID)
        }

        let chunks = Self.chunkUTF16Safe(insertText, maxCodeUnits: Self.maxLiveUnicodeChunkUTF16Units)
        for chunk in chunks {
            guard liveDeltaSender.postUnicodeString(chunk, userData: Self.syntheticPasteUserData) else {
                return false
            }
        }
        return true
    }

    func eraseTypedCharacters(count: Int, expectedTarget: TargetAppSnapshot?) async {
        guard count > 0 else { return }

        guard !environmentChecker.isSecureEventInputEnabled(),
              environmentChecker.isAccessibilityTrusted() else {
            return
        }

        // 1. Prefer direct zero-keystroke AX range replacement on the locked element (zero kVK_Delete!).
        if let locked = matchingLockedTarget(for: expectedTarget) {
            if locked.snapshot.isSecure || locked.snapshot.isNonEditable || locked.isInvalidated {
                return
            }

            if !locked.directAXBroken {
                let axOutcome = await performDirectAXMutationOnLockedTarget(
                    eraseCount: count,
                    insertText: "",
                    locked: locked
                )

                switch axOutcome.result {
                case .success:
                    lastUsedDirectAXWrite = true
                    lastUsedMenuPasteAction = false
                    return
                case .secureField, .permissionDenied:
                    return
                case .invalidElement:
                    markLockedTargetInvalidated(elementID: locked.snapshot.elementID)
                    return
                case .unsupported, .failed:
                    if axOutcome.spanDiverged {
                        return
                    }
                    break
                }
            }
        }

        // 2. Fallback: only post kVK_Delete if the original target app is STILL frontmost.
        guard isTargetAndBasicPermissionsValid(expectedTarget: expectedTarget) else {
            return
        }

        lastUsedDirectAXWrite = false
        lastUsedMenuPasteAction = false
        _ = liveDeltaSender.postBackspace(count: count, userData: Self.syntheticPasteUserData)
    }

    func stopAndCleanUp() {
        flushPendingRestore()
        lockedTarget = nil
    }

    /// Splits `text` into chunks each containing at most `maxCodeUnits` UTF-16 code units without breaking surrogate pairs.
    nonisolated static func chunkUTF16Safe(_ text: String, maxCodeUnits: Int = 16) -> [String] {
        guard !text.isEmpty, maxCodeUnits > 0 else { return [] }

        var chunks: [String] = []
        var currentChunk = ""
        var currentUTF16Count = 0

        for scalar in text.unicodeScalars {
            let scalarUnits = scalar.utf16.count
            if currentUTF16Count + scalarUnits > maxCodeUnits && !currentChunk.isEmpty {
                chunks.append(currentChunk)
                currentChunk = ""
                currentUTF16Count = 0
            }
            currentChunk.unicodeScalars.append(scalar)
            currentUTF16Count += scalarUnits
        }

        if !currentChunk.isEmpty {
            chunks.append(currentChunk)
        }
        return chunks
    }

    /// Computes the UTF-16 length of the trailing `eraseCount` Swift `Character`s in `writtenText`.
    /// When `clampToWrittenText` is true and `writtenText` is non-empty, never returns more than `writtenText.utf16.count`.
    nonisolated static func erasedUTF16Length(
        eraseCount: Int,
        in writtenText: String,
        clampToWrittenText: Bool = true
    ) -> Int {
        guard eraseCount > 0 else { return 0 }
        if writtenText.isEmpty {
            return eraseCount
        }
        let suffix = writtenText.suffix(eraseCount)
        if clampToWrittenText || suffix.count == eraseCount {
            return suffix.utf16.count
        }
        return suffix.utf16.count + (eraseCount - suffix.count)
    }

    /// Replaces a UTF-16 range inside `source`, clamping bounds safely and never splitting UTF-16 surrogate pairs.
    nonisolated static func replacingUTF16Range(
        in source: String,
        range: UTF16TextRange,
        with replacement: String
    ) -> (result: String, appliedRange: UTF16TextRange) {
        let nsSource = source as NSString
        let total = nsSource.length

        let clampedLength = max(0, range.length)
        var start = min(max(0, range.location), total)
        var end = start + min(clampedLength, total - start)

        if start > 0 && start < total && UTF16.isTrailSurrogate(nsSource.character(at: start)) {
            start -= 1
        }
        if clampedLength == 0 {
            end = start
        } else if end > start && end < total && UTF16.isTrailSurrogate(nsSource.character(at: end)) {
            end += 1
        }

        let applied = UTF16TextRange(location: start, length: end - start)
        let updated = nsSource.replacingCharacters(
            in: NSRange(location: applied.location, length: applied.length),
            with: replacement
        )
        return (updated, applied)
    }

    /// Classifies a raw `AXError` into a structured `AXTextMutationResult`.
    nonisolated static func classifyAXError(_ error: AXError) -> AXTextMutationResult {
        switch error {
        case .success:
            return .success(newSelectedRange: nil, newValueLength: nil)
        case .invalidUIElement:
            return .invalidElement
        case .apiDisabled:
            return .permissionDenied
        case .attributeUnsupported, .notImplemented, .actionUnsupported, .noValue, .illegalArgument, .cannotComplete:
            return .unsupported
        default:
            return .failed(rawError: error.rawValue)
        }
    }

    /// Executes a direct zero-keystroke Accessibility mutation (`kAXSelectedTextAttribute` first,
    /// falling back to `kAXValueAttribute` range replacement) on `handle`.
    nonisolated static func applyAXMutation(
        eraseCount: Int,
        insertText: String,
        to handle: any AXElementHandle,
        using driver: any AXTextDriving,
        state: AXMutationState,
        verifyMutation: Bool = false
    ) -> (result: AXTextMutationResult, updatedState: AXMutationState) {
        let outcome = applyAXMutationDetailed(
            eraseCount: eraseCount,
            insertText: insertText,
            to: handle,
            using: driver,
            state: state,
            verifyMutation: verifyMutation
        )
        return (outcome.result, outcome.updatedState)
    }

    private nonisolated static func applyAXMutationDetailed(
        eraseCount: Int,
        insertText: String,
        to handle: any AXElementHandle,
        using driver: any AXTextDriving,
        state: AXMutationState,
        verifyMutation: Bool
    ) -> AXMutationAttemptOutcome {
        let safeEraseCount = max(0, eraseCount)
        if safeEraseCount == 0 && insertText.isEmpty {
            return AXMutationAttemptOutcome(
                result: .success(newSelectedRange: nil, newValueLength: state.lastKnownValueLength),
                updatedState: state,
                silentNoOp: false,
                spanDiverged: false,
                directAXBroken: false
            )
        }

        let inspection: AXElementInspection
        switch driver.inspectElement(handle, includeValue: false) {
        case .success(let info):
            inspection = info
        case .failure(let error):
            return AXMutationAttemptOutcome(
                result: classifyAXError(error),
                updatedState: state,
                silentNoOp: false,
                spanDiverged: false,
                directAXBroken: false
            )
        }

        if inspection.isSecure {
            return AXMutationAttemptOutcome(
                result: .secureField,
                updatedState: state,
                silentNoOp: false,
                spanDiverged: false,
                directAXBroken: false
            )
        }
        if inspection.isNonEditable {
            return AXMutationAttemptOutcome(
                result: .unsupported,
                updatedState: state,
                silentNoOp: false,
                spanDiverged: false,
                directAXBroken: false
            )
        }

        var nextState = state
        let knownLength = inspection.currentValueLength ?? state.lastKnownValueLength

        if nextState.insertionStartUTF16 == nil, let range = inspection.selectedRange {
            nextState.insertionStartUTF16 = range.location
            if nextState.writtenText.isEmpty && nextState.pendingInitialReplaceLength == 0 {
                nextState.pendingInitialReplaceLength = range.length
            }
        }

        let eraseUTF16: Int
        if safeEraseCount > 0 {
            eraseUTF16 = erasedUTF16Length(
                eraseCount: safeEraseCount,
                in: nextState.writtenText,
                clampToWrittenText: !nextState.writtenText.isEmpty && nextState.insertionStartUTF16 != nil
            )
        } else if nextState.writtenText.isEmpty {
            eraseUTF16 = max(0, nextState.pendingInitialReplaceLength)
        } else {
            eraseUTF16 = 0
        }

        let anchorRange: UTF16TextRange?
        if let start = nextState.insertionStartUTF16 {
            let replaceStart: Int
            let replaceLen: Int
            if nextState.writtenText.isEmpty && safeEraseCount == 0 {
                replaceStart = max(0, start)
                replaceLen = max(0, nextState.pendingInitialReplaceLength)
            } else {
                let spanEnd = max(0, start + nextState.writtenText.utf16.count)
                replaceStart = max(0, spanEnd - eraseUTF16)
                replaceLen = max(0, spanEnd - replaceStart)
            }

            if let knownLength {
                let safeKnown = max(0, knownLength)
                let clampedStart = min(replaceStart, safeKnown)
                let clampedLen = min(replaceLen, safeKnown - clampedStart)
                anchorRange = UTF16TextRange(location: clampedStart, length: clampedLen)
            } else {
                anchorRange = UTF16TextRange(location: replaceStart, length: replaceLen)
            }
        } else {
            anchorRange = nil
        }

        var sawSilentNoOp = false

        // Strategy A: Surgical range + kAXSelectedTextAttribute (preserves rich text formatting, O(delta)).
        if inspection.isSelectedTextSettable {
            let isFirstPureInsert = nextState.writtenText.isEmpty && safeEraseCount == 0 && nextState.pendingInitialReplaceLength == 0
            let preValueForVerify: String?
            let preLengthForVerify: Int?
            if verifyMutation {
                if inspection.isValueReadable, case .success(let value) = driver.copyValue(of: handle) {
                    preValueForVerify = value
                    preLengthForVerify = value.utf16.count
                } else {
                    preValueForVerify = nil
                    preLengthForVerify = inspection.currentValueLength
                }
            } else {
                preValueForVerify = nil
                preLengthForVerify = nil
            }

            // On the very first pure insertion, write straight at the live cursor WITHOUT calling
            // setSelectedRange(anchorRange) so apps that report location: 0 never jump to the start!
            if !isFirstPureInsert, let anchorRange, inspection.isSelectedTextRangeSettable {
                let rangeError = driver.setSelectedRange(anchorRange, on: handle)
                if rangeError == .invalidUIElement {
                    return AXMutationAttemptOutcome(
                        result: .invalidElement,
                        updatedState: state,
                        silentNoOp: false,
                        spanDiverged: false,
                        directAXBroken: false
                    )
                }
                if rangeError == .apiDisabled {
                    return AXMutationAttemptOutcome(
                        result: .permissionDenied,
                        updatedState: state,
                        silentNoOp: false,
                        spanDiverged: false,
                        directAXBroken: false
                    )
                }
                if rangeError == .success {
                    let preSelectedRangeForVerify: UTF16TextRange?
                    if verifyMutation {
                        if case .success(let currentRange) = driver.copySelectedRange(of: handle) {
                            preSelectedRangeForVerify = currentRange
                        } else {
                            preSelectedRangeForVerify = anchorRange
                        }
                    } else {
                        preSelectedRangeForVerify = nil
                    }

                    let textError = driver.setSelectedText(insertText, on: handle)
                    if textError == .success {
                        let verifiedOK = !verifyMutation || !mutationExpectsVisibleChange(
                            insertText: insertText,
                            eraseUTF16: eraseUTF16,
                            preValue: preValueForVerify,
                            anchorRange: anchorRange
                        ) || verifyAXMutationTookEffect(
                            handle: handle,
                            driver: driver,
                            preValue: preValueForVerify,
                            preValueLength: preLengthForVerify,
                            preSelectedRange: preSelectedRangeForVerify
                        )

                        if verifiedOK {
                            updateMutationState(
                                &nextState,
                                appliedRange: anchorRange,
                                eraseCount: safeEraseCount,
                                insertText: insertText,
                                newValueLength: knownLength.map { max(0, $0 - anchorRange.length + insertText.utf16.count) },
                                usedSelectedText: true
                            )
                            let newCaret = UTF16TextRange(
                                location: anchorRange.location + insertText.utf16.count,
                                length: 0
                            )
                            return AXMutationAttemptOutcome(
                                result: .success(newSelectedRange: newCaret, newValueLength: nextState.lastKnownValueLength),
                                updatedState: nextState,
                                silentNoOp: false,
                                spanDiverged: false,
                                directAXBroken: false
                            )
                        } else {
                            sawSilentNoOp = true
                        }
                    } else if textError == .invalidUIElement {
                        return AXMutationAttemptOutcome(
                            result: .invalidElement,
                            updatedState: state,
                            silentNoOp: false,
                            spanDiverged: false,
                            directAXBroken: false
                        )
                    } else if textError == .apiDisabled {
                        return AXMutationAttemptOutcome(
                            result: .permissionDenied,
                            updatedState: state,
                            silentNoOp: false,
                            spanDiverged: false,
                            directAXBroken: false
                        )
                    }
                }
            } else if eraseUTF16 == 0 && (isFirstPureInsert || anchorRange == nil) {
                let preSelectedRangeForVerify = verifyMutation ? inspection.selectedRange : nil
                let textError = driver.setSelectedText(insertText, on: handle)
                if textError == .success {
                    let verifiedOK = !verifyMutation || !mutationExpectsVisibleChange(
                        insertText: insertText,
                        eraseUTF16: 0,
                        preValue: preValueForVerify,
                        anchorRange: nil
                    ) || verifyAXMutationTookEffect(
                        handle: handle,
                        driver: driver,
                        preValue: preValueForVerify,
                        preValueLength: preLengthForVerify,
                        preSelectedRange: preSelectedRangeForVerify
                    )

                    if verifiedOK {
                        updateMutationState(
                            &nextState,
                            appliedRange: nil,
                            eraseCount: 0,
                            insertText: insertText,
                            newValueLength: knownLength.map { max(0, $0 + insertText.utf16.count) },
                            usedSelectedText: true
                        )
                        return AXMutationAttemptOutcome(
                            result: .success(newSelectedRange: nil, newValueLength: nextState.lastKnownValueLength),
                            updatedState: nextState,
                            silentNoOp: false,
                            spanDiverged: false,
                            directAXBroken: false
                        )
                    } else {
                        sawSilentNoOp = true
                    }
                } else if textError == .invalidUIElement {
                    return AXMutationAttemptOutcome(
                        result: .invalidElement,
                        updatedState: state,
                        silentNoOp: false,
                        spanDiverged: false,
                        directAXBroken: false
                    )
                } else if textError == .apiDisabled {
                    return AXMutationAttemptOutcome(
                        result: .permissionDenied,
                        updatedState: state,
                        silentNoOp: false,
                        spanDiverged: false,
                        directAXBroken: false
                    )
                }
            }
        }

        // Strategy B: Full-value kAXValueAttribute replacement (works even when kAXSelectedTextAttribute
        // is not settable, with UTF-16 clamping, surrogate-pair safety, and manual-edit divergence guard).
        if inspection.isValueSettable {
            let currentValue: String
            switch driver.copyValue(of: handle) {
            case .success(let value):
                currentValue = value
            case .failure(let error):
                return AXMutationAttemptOutcome(
                    result: classifyAXError(error),
                    updatedState: state,
                    silentNoOp: sawSilentNoOp,
                    spanDiverged: false,
                    directAXBroken: sawSilentNoOp
                )
            }

            guard let targetRange = resolveValueReplacementRange(
                in: currentValue,
                anchorRange: anchorRange,
                writtenText: nextState.writtenText,
                preferredStart: nextState.insertionStartUTF16,
                eraseCount: safeEraseCount
            ) else {
                // Never call setValue to overwrite text if the user's field diverged from Hush's tracked span!
                return AXMutationAttemptOutcome(
                    result: .unsupported,
                    updatedState: state,
                    silentNoOp: sawSilentNoOp,
                    spanDiverged: true,
                    directAXBroken: false
                )
            }

            let (updatedValue, appliedRange) = replacingUTF16Range(
                in: currentValue,
                range: targetRange.range,
                with: insertText
            )

            let writeError = driver.setValue(updatedValue, on: handle)
            guard writeError == .success else {
                return AXMutationAttemptOutcome(
                    result: classifyAXError(writeError),
                    updatedState: state,
                    silentNoOp: sawSilentNoOp,
                    spanDiverged: false,
                    directAXBroken: sawSilentNoOp
                )
            }

            if verifyMutation && updatedValue != currentValue {
                let verifiedOK = verifyAXMutationTookEffect(
                    handle: handle,
                    driver: driver,
                    preValue: currentValue,
                    preValueLength: currentValue.utf16.count,
                    preSelectedRange: nil
                )
                if !verifiedOK {
                    return AXMutationAttemptOutcome(
                        result: .unsupported,
                        updatedState: state,
                        silentNoOp: true,
                        spanDiverged: false,
                        directAXBroken: true
                    )
                }
            }

            let newCaret = UTF16TextRange(
                location: appliedRange.location + insertText.utf16.count,
                length: 0
            )
            if inspection.isSelectedTextRangeSettable {
                _ = driver.setSelectedRange(newCaret, on: handle)
            }

            if let adjustedStart = targetRange.adjustedStart {
                nextState.insertionStartUTF16 = adjustedStart
            }
            updateMutationState(
                &nextState,
                appliedRange: appliedRange,
                eraseCount: safeEraseCount,
                insertText: insertText,
                newValueLength: updatedValue.utf16.count,
                usedSelectedText: false
            )
            return AXMutationAttemptOutcome(
                result: .success(newSelectedRange: newCaret, newValueLength: updatedValue.utf16.count),
                updatedState: nextState,
                silentNoOp: false,
                spanDiverged: false,
                directAXBroken: false
            )
        }

        return AXMutationAttemptOutcome(
            result: .unsupported,
            updatedState: state,
            silentNoOp: sawSilentNoOp,
            spanDiverged: false,
            directAXBroken: sawSilentNoOp
        )
    }

    private nonisolated static func mutationExpectsVisibleChange(
        insertText: String,
        eraseUTF16: Int,
        preValue: String?,
        anchorRange: UTF16TextRange?
    ) -> Bool {
        if !insertText.isEmpty && eraseUTF16 == 0 {
            return true
        }
        if insertText.isEmpty && eraseUTF16 > 0 {
            if let preValue, preValue.isEmpty {
                return false
            }
            return true
        }
        if let preValue, let anchorRange, anchorRange.location >= 0 {
            let nsValue = preValue as NSString
            if anchorRange.upperBound <= nsValue.length {
                let currentSlice = nsValue.substring(with: NSRange(location: anchorRange.location, length: anchorRange.length))
                return currentSlice != insertText
            }
        }
        return !insertText.isEmpty || eraseUTF16 > 0
    }

    private nonisolated static func verifyAXMutationTookEffect(
        handle: any AXElementHandle,
        driver: any AXTextDriving,
        preValue: String?,
        preValueLength: Int?,
        preSelectedRange: UTF16TextRange?
    ) -> Bool {
        var comparedAny = false

        if let preValue {
            if case .success(let postValue) = driver.copyValue(of: handle) {
                comparedAny = true
                if postValue != preValue {
                    return true
                }
            }
        } else if let preValueLength {
            if case .success(let postInfo) = driver.inspectElement(handle, includeValue: false),
               let postLength = postInfo.currentValueLength {
                comparedAny = true
                if postLength != preValueLength {
                    return true
                }
            }
        }

        if let preSelectedRange {
            if case .success(let postRange) = driver.copySelectedRange(of: handle) {
                comparedAny = true
                if postRange != preSelectedRange {
                    return true
                }
            }
        }

        // If every post-write read failed, avoid treating a transient read failure as a silent no-op.
        return !comparedAny
    }

    private nonisolated static func resolveValueReplacementRange(
        in currentValue: String,
        anchorRange: UTF16TextRange?,
        writtenText: String,
        preferredStart: Int?,
        eraseCount: Int
    ) -> (range: UTF16TextRange, adjustedStart: Int?)? {
        guard let anchorRange else {
            let end = currentValue.utf16.count
            return (UTF16TextRange(location: end, length: 0), nil)
        }

        let nsValue = currentValue as NSString
        if !writtenText.isEmpty {
            if eraseCount > 0 {
                let dropCount = min(eraseCount, writtenText.count)
                let expectedErased = String(writtenText.suffix(dropCount))
                if anchorRange.location >= 0,
                   anchorRange.upperBound <= nsValue.length {
                    let actual = nsValue.substring(with: NSRange(location: anchorRange.location, length: anchorRange.length))
                    if actual == expectedErased {
                        if let preferredStart,
                           preferredStart >= 0,
                           preferredStart + writtenText.utf16.count <= nsValue.length {
                            let actualSpan = nsValue.substring(
                                with: NSRange(location: preferredStart, length: writtenText.utf16.count)
                            )
                            if actualSpan == writtenText {
                                return (anchorRange, nil)
                            }
                        } else {
                            return (anchorRange, nil)
                        }
                    }
                }

                // If user edited earlier in the same text box, relocate our exact written span nearest to preferredStart.
                if let relocatedStart = findNearestUTF16Occurrence(
                    of: writtenText,
                    in: nsValue,
                    near: preferredStart ?? anchorRange.location
                ) {
                    let spanEnd = relocatedStart + writtenText.utf16.count
                    let erasedLen = expectedErased.utf16.count
                    return (
                        UTF16TextRange(location: max(relocatedStart, spanEnd - erasedLen), length: erasedLen),
                        relocatedStart
                    )
                }

                // User manually edited/deleted inside Hush's tracked span: refuse to overwrite with setValue.
                return nil
            } else {
                if let preferredStart,
                   preferredStart >= 0,
                   preferredStart + writtenText.utf16.count <= nsValue.length {
                    let actualSpan = nsValue.substring(
                        with: NSRange(location: preferredStart, length: writtenText.utf16.count)
                    )
                    if actualSpan == writtenText {
                        return (anchorRange, nil)
                    }
                }

                if let relocatedStart = findNearestUTF16Occurrence(
                    of: writtenText,
                    in: nsValue,
                    near: preferredStart ?? anchorRange.location
                ) {
                    let relocatedEnd = relocatedStart + writtenText.utf16.count
                    return (UTF16TextRange(location: relocatedEnd, length: 0), relocatedStart)
                }

                // User manually edited/deleted inside Hush's tracked span: refuse to overwrite with setValue.
                return nil
            }
        }

        return (anchorRange, nil)
    }

    private nonisolated static func findNearestUTF16Occurrence(
        of needle: String,
        in haystack: NSString,
        near targetOffset: Int
    ) -> Int? {
        guard !needle.isEmpty, haystack.length > 0 else { return nil }
        var searchRange = NSRange(location: 0, length: haystack.length)
        var bestLocation: Int?
        var bestDistance = Int.max

        while searchRange.length > 0 {
            let found = haystack.range(of: needle, options: [], range: searchRange)
            guard found.location != NSNotFound else { break }
            let distance = abs(found.location - targetOffset)
            if distance < bestDistance {
                bestDistance = distance
                bestLocation = found.location
            }
            let nextStart = found.location + max(1, found.length)
            if nextStart >= haystack.length { break }
            searchRange = NSRange(location: nextStart, length: haystack.length - nextStart)
        }
        return bestLocation
    }

    private nonisolated static func updateMutationState(
        _ state: inout AXMutationState,
        appliedRange: UTF16TextRange?,
        eraseCount: Int,
        insertText: String,
        newValueLength: Int?,
        usedSelectedText: Bool
    ) {
        if state.writtenText.isEmpty, let appliedRange {
            state.insertionStartUTF16 = appliedRange.location
        }

        if eraseCount > 0 && !state.writtenText.isEmpty {
            let dropCount = min(eraseCount, state.writtenText.count)
            state.writtenText = String(state.writtenText.dropLast(dropCount))
        }
        state.writtenText.append(contentsOf: insertText)
        state.pendingInitialReplaceLength = 0
        state.lastKnownValueLength = newValueLength
        state.usedSelectedTextStrategy = usedSelectedText
    }

    private func resolveInitialFocusedElement(for pid: pid_t) -> (any AXElementHandle)? {
        if case .success(let systemHandle) = axDriver.copyFocusedElement() {
            if let elementPID = axDriver.copyPID(of: systemHandle) {
                if elementPID == pid {
                    return systemHandle
                }
            } else {
                return systemHandle
            }
        }

        if case .success(let appHandle) = axDriver.copyFocusedElement(forProcessIdentifier: pid) {
            if let elementPID = axDriver.copyPID(of: appHandle), elementPID != pid {
                return nil
            }
            return appHandle
        }

        return nil
    }

    private func matchingLockedTarget(for expectedTarget: TargetAppSnapshot?) -> LockedTarget? {
        guard let lockedTarget else { return nil }
        if let expectedTarget, lockedTarget.snapshot.app.processIdentifier != expectedTarget.processIdentifier {
            return nil
        }
        return lockedTarget
    }

    private func markLockedTargetInvalidated(elementID: UUID) {
        guard lockedTarget?.snapshot.elementID == elementID else { return }
        lockedTarget?.isInvalidated = true
    }

    private func invalidatedLockedTargetFailure(for targetApp: TargetAppSnapshot) -> TextInsertionOutcome {
        if let currentFrontmost = frontmostAppProvider.frontmostApplication(),
           currentFrontmost.processIdentifier != targetApp.processIdentifier {
            return .failed(.focusChanged)
        }
        return .failed(.noFocusedElement)
    }

    private func handleAccessibilityDeniedForInsert(
        _ text: String,
        expectedTarget: TargetAppSnapshot?
    ) -> TextInsertionOutcome {
        guard let currentFrontmost = frontmostAppProvider.frontmostApplication() else {
            return .failed(.targetAppUnavailable)
        }
        if let expectedTarget, expectedTarget.processIdentifier != currentFrontmost.processIdentifier {
            return .failed(.focusChanged)
        }
        return copyPersistentlyToClipboard(text, fallbackReason: .accessibilityDenied)
    }

    private static func isSelfProcess(_ pid: pid_t) -> Bool {
        pid == ProcessInfo.processInfo.processIdentifier
    }

    private nonisolated static func normalizeForSpanComparison(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
    }

    private func performDirectAXMutationOnLockedTarget(
        eraseCount: Int,
        insertText: String,
        locked: LockedTarget
    ) async -> AXMutationAttemptOutcome {
        let targetPID = locked.snapshot.app.processIdentifier
        let elementID = locked.snapshot.elementID
        let handle = locked.handle
        let initialState = locked.mutationState
        let driver = axDriver
        let shouldVerify = !locked.hasPerformedDirectAXWrite

        // CRITICAL: Never call AXUIElement* on our own process from a background thread —
        // HIServices dispatches synchronously in-process into AppKit/HIToolbox, triggering SIGTRAP!
        let outcome: AXMutationAttemptOutcome
        if Self.isSelfProcess(targetPID) {
            outcome = Self.applyAXMutationDetailed(
                eraseCount: eraseCount,
                insertText: insertText,
                to: handle,
                using: driver,
                state: initialState,
                verifyMutation: shouldVerify
            )
        } else {
            outcome = await Task.detached(priority: .userInitiated) {
                Self.applyAXMutationDetailed(
                    eraseCount: eraseCount,
                    insertText: insertText,
                    to: handle,
                    using: driver,
                    state: initialState,
                    verifyMutation: shouldVerify
                )
            }.value
        }

        if lockedTarget?.snapshot.elementID == elementID {
            switch outcome.result {
            case .success:
                lockedTarget?.mutationState = outcome.updatedState
                lockedTarget?.hasPerformedDirectAXWrite = true
            case .unsupported:
                if outcome.silentNoOp || outcome.directAXBroken || (!locked.hasPerformedDirectAXWrite && !outcome.spanDiverged) {
                    lockedTarget?.directAXBroken = true
                }
            default:
                if outcome.silentNoOp || outcome.directAXBroken {
                    lockedTarget?.directAXBroken = true
                }
            }
        }
        return outcome
    }

    private func attemptDirectAXInsertOnCurrentFocus(
        text: String,
        expectedPID: pid_t
    ) async -> AXTextMutationResult? {
        let driver = axDriver
        let work: @Sendable () -> AXMutationAttemptOutcome? = {
            guard case .success(let handle) = driver.copyFocusedElement() else {
                return nil
            }
            if let elementPID = driver.copyPID(of: handle), elementPID != expectedPID {
                return nil
            }
            return Self.applyAXMutationDetailed(
                eraseCount: 0,
                insertText: text,
                to: handle,
                using: driver,
                state: AXMutationState(),
                verifyMutation: true
            )
        }

        let outcome: AXMutationAttemptOutcome?
        if Self.isSelfProcess(expectedPID) {
            outcome = work()
        } else {
            outcome = await Task.detached(priority: .userInitiated, operation: work).value
        }

        guard let outcome else { return nil }
        return outcome.result
    }

    private func performTransientClipboardPaste(
        _ text: String,
        targetPID: pid_t?,
        persistClipboard: Bool = false
    ) async -> TextInsertionOutcome {
        let snapshot = pasteboard.captureSnapshot(maxTotalBytes: Self.maxSnapshotBytes)

        let wrote: Bool
        if persistClipboard {
            // Write persistently when the caller always leaves the final transcript on the clipboard:
            // eliminates the 250ms restore race with Electron/Antigravity async paste reads.
            wrote = pasteboard.writePersistentString(text)
        } else {
            wrote = pasteboard.writeTransientString(text)
        }

        guard wrote else {
            pasteboard.restoreSnapshot(snapshot)
            return .failed(.clipboardWriteFailed)
        }

        let expectedChangeCount = pasteboard.changeCount
        var pastedViaMenu = false

        // Prefer zero-Klack Edit → Paste AX menu action first (no synthetic CGEvent keystrokes!).
        if let targetPID {
            let performer = menuPastePerformer
            if Self.isSelfProcess(targetPID) {
                pastedViaMenu = performer.performPaste(forProcessIdentifier: targetPID)
            } else {
                pastedViaMenu = await Task.detached(priority: .userInitiated) {
                    performer.performPaste(forProcessIdentifier: targetPID)
                }.value
            }
        }

        if pastedViaMenu {
            lastUsedMenuPasteAction = true
        } else {
            lastUsedMenuPasteAction = false
            guard environmentChecker.isPostEventAuthorized() else {
                if !persistClipboard {
                    guard pasteboard.writePersistentString(text) else {
                        pasteboard.restoreSnapshot(snapshot)
                        return .failed(.clipboardWriteFailed)
                    }
                }
                return .copiedToClipboard(.postEventDenied)
            }

            let pasteKeyCode = keyCodeResolver.resolvePasteVirtualKeyCode()
            guard pasteEventPoster.postPasteShortcut(
                virtualKeyCode: pasteKeyCode,
                userData: Self.syntheticPasteUserData
            ) else {
                if !persistClipboard {
                    guard pasteboard.writePersistentString(text) else {
                        pasteboard.restoreSnapshot(snapshot)
                        return .failed(.clipboardWriteFailed)
                    }
                }
                return .copiedToClipboard(.pasteEventFailed)
            }
        }

        if !persistClipboard {
            await scheduleAndAwaitClipboardRestore(
                expectedChangeCount: expectedChangeCount,
                snapshot: snapshot
            )
        }

        return .pasted
    }

    private func verifyFrontmostEditableForMenuPasteOrLegacy(expectedTarget: TargetAppSnapshot?) async -> pid_t? {
        guard let initialFrontmost = frontmostAppProvider.frontmostApplication() else {
            return nil
        }
        if let expectedTarget, expectedTarget.processIdentifier != initialFrontmost.processIdentifier {
            return nil
        }
        guard !environmentChecker.isSecureEventInputEnabled(),
              environmentChecker.isAccessibilityTrusted() else {
            return nil
        }

        let elementStatus = await environmentChecker.inspectFocusedElement()
        guard elementStatus == .editableOrAllowed else {
            return nil
        }

        guard let currentFrontmost = frontmostAppProvider.frontmostApplication() else {
            return nil
        }
        if let expectedTarget, expectedTarget.processIdentifier != currentFrontmost.processIdentifier {
            return nil
        }
        guard !environmentChecker.isSecureEventInputEnabled(),
              environmentChecker.isAccessibilityTrusted() else {
            return nil
        }
        return currentFrontmost.processIdentifier
    }

    private func canTypeLegacyLiveAtCursor(expectedTarget: TargetAppSnapshot?) async -> Bool {
        guard isTargetAndBasicPermissionsValid(expectedTarget: expectedTarget) else {
            return false
        }

        let elementStatus = await environmentChecker.inspectFocusedElement()
        guard elementStatus == .editableOrAllowed else {
            return false
        }

        return isTargetAndBasicPermissionsValid(expectedTarget: expectedTarget)
    }

    private func isTargetAndBasicPermissionsValid(expectedTarget: TargetAppSnapshot?) -> Bool {
        guard let currentFrontmost = frontmostAppProvider.frontmostApplication() else {
            return false
        }
        if let expectedTarget, expectedTarget.processIdentifier != currentFrontmost.processIdentifier {
            return false
        }
        guard !environmentChecker.isSecureEventInputEnabled(),
              environmentChecker.isAccessibilityTrusted(),
              environmentChecker.isPostEventAuthorized() else {
            return false
        }
        return true
    }

    private func pasteTransientForLiveDelta(_ text: String, targetPID: pid_t?) async -> Bool {
        flushPendingRestore()

        let snapshot = pasteboard.captureSnapshot(maxTotalBytes: Self.maxSnapshotBytes)
        guard pasteboard.writeTransientString(text) else {
            pasteboard.restoreSnapshot(snapshot)
            return false
        }

        let expectedChangeCount = pasteboard.changeCount
        var pastedViaMenu = false

        // Prefer zero-Klack Edit → Paste AX menu action first.
        if let targetPID {
            let performer = menuPastePerformer
            if Self.isSelfProcess(targetPID) {
                pastedViaMenu = performer.performPaste(forProcessIdentifier: targetPID)
            } else {
                pastedViaMenu = await Task.detached(priority: .userInitiated) {
                    performer.performPaste(forProcessIdentifier: targetPID)
                }.value
            }
        }

        if pastedViaMenu {
            lastUsedMenuPasteAction = true
        } else {
            lastUsedMenuPasteAction = false
            guard environmentChecker.isPostEventAuthorized() else {
                pasteboard.restoreSnapshot(snapshot)
                return false
            }

            let pasteKeyCode = keyCodeResolver.resolvePasteVirtualKeyCode()
            guard pasteEventPoster.postPasteShortcut(
                virtualKeyCode: pasteKeyCode,
                userData: Self.syntheticPasteUserData
            ) else {
                pasteboard.restoreSnapshot(snapshot)
                return false
            }
        }

        await scheduleAndAwaitClipboardRestore(
            expectedChangeCount: expectedChangeCount,
            snapshot: snapshot
        )
        return true
    }

    private func scheduleAndAwaitClipboardRestore(
        expectedChangeCount: Int,
        snapshot: PasteboardSnapshot
    ) async {
        let token = UUID()
        pendingRestore = PendingRestore(
            token: token,
            expectedChangeCount: expectedChangeCount,
            snapshot: snapshot
        )

        if restoreGraceDuration <= .zero {
            completePendingRestoreIfCurrent(token: token)
            return
        }

        let graceDuration = restoreGraceDuration
        let restoreTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: graceDuration)
            } catch {
                return
            }
            self?.completePendingRestoreIfCurrent(token: token)
        }
        pendingRestoreTask = restoreTask
        await restoreTask.value
    }

    private func copyPersistentlyToClipboard(
        _ text: String,
        fallbackReason: ClipboardFallbackReason
    ) -> TextInsertionOutcome {
        let snapshot = pasteboard.captureSnapshot(maxTotalBytes: Self.maxSnapshotBytes)
        guard pasteboard.writePersistentString(text) else {
            pasteboard.restoreSnapshot(snapshot)
            return .failed(.clipboardWriteFailed)
        }
        return .copiedToClipboard(fallbackReason)
    }

    private func flushPendingRestore() {
        pendingRestoreTask?.cancel()
        pendingRestoreTask = nil

        guard let pending = pendingRestore else {
            return
        }
        pendingRestore = nil
        restoreIfChangeCountMatches(pending)
    }

    private func completePendingRestoreIfCurrent(token: UUID) {
        guard let pending = pendingRestore, pending.token == token else {
            return
        }
        pendingRestore = nil
        pendingRestoreTask = nil
        restoreIfChangeCountMatches(pending)
    }

    private func restoreIfChangeCountMatches(_ pending: PendingRestore) {
        guard pasteboard.changeCount == pending.expectedChangeCount else {
            return
        }
        pasteboard.restoreSnapshot(pending.snapshot)
    }
}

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
    let isComplete: Bool

    init(changeCount: Int, items: [PasteboardItemSnapshot], isComplete: Bool = true) {
        self.changeCount = changeCount
        self.items = items
        self.isComplete = isComplete
    }
}

/// Protocol for services that capture target context and insert dictated text.
@MainActor
protocol TextInserting: AnyObject, AppResource {
    func captureTargetApp() -> TargetAppSnapshot?
    func insert(_ text: String, expectedTarget: TargetAppSnapshot?) async -> TextInsertionOutcome
    func insert(_ text: String, expectedTarget: TargetAppSnapshot?, persistClipboard: Bool) async -> TextInsertionOutcome
    func canTypeLiveAtCursor(expectedTarget: TargetAppSnapshot?) async -> Bool
    func applyIncrementalDelta(eraseCount: Int, insertText: String, expectedTarget: TargetAppSnapshot?) async -> Bool
    func eraseTypedCharacters(count: Int, expectedTarget: TargetAppSnapshot?) async
    @discardableResult
    func copyTextPermanently(_ text: String) -> Bool
    func clearLockedTarget()
    func verifyCommittedSpanIntact(_ expectedText: String, expectedTarget: TargetAppSnapshot?) async -> Bool?
}

extension TextInserting {
    func insert(_ text: String, expectedTarget: TargetAppSnapshot?, persistClipboard: Bool) async -> TextInsertionOutcome {
        await insert(text, expectedTarget: expectedTarget)
    }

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

    func clearLockedTarget() {}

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

/// Posts a synthetic `⌘V` keyboard shortcut event sequence.
@MainActor
protocol PasteEventPosting: AnyObject {
    func postPasteShortcut(virtualKeyCode: CGKeyCode, userData: Int64) -> Bool
    func postPasteShortcutAsync(virtualKeyCode: CGKeyCode, userData: Int64) async -> Bool
    func postPasteShortcutAsync(
        virtualKeyCode: CGKeyCode,
        userData: Int64,
        shouldProceed: (@MainActor () -> Bool)?
    ) async -> Bool
}

extension PasteEventPosting {
    func postPasteShortcutAsync(virtualKeyCode: CGKeyCode, userData: Int64) async -> Bool {
        postPasteShortcut(virtualKeyCode: virtualKeyCode, userData: userData)
    }

    func postPasteShortcutAsync(
        virtualKeyCode: CGKeyCode,
        userData: Int64,
        shouldProceed: (@MainActor () -> Bool)?
    ) async -> Bool {
        if let shouldProceed, !shouldProceed() {
            return false
        }
        return await postPasteShortcutAsync(virtualKeyCode: virtualKeyCode, userData: userData)
    }
}

/// Posts synthetic Backspace (`kVK_Delete`) and Unicode keystroke events for live incremental cursor typing.
@MainActor
protocol LiveDeltaSending: AnyObject {
    func postBackspace(count: Int, userData: Int64) -> Bool
    func postBackspaceAsync(count: Int, userData: Int64) async -> Bool
    func postUnicodeString(_ string: String, userData: Int64) -> Bool
}

extension LiveDeltaSending {
    func postBackspaceAsync(count: Int, userData: Int64) async -> Bool {
        postBackspace(count: count, userData: userData)
    }
}

/// Live macOS Accessibility, PostEvent, and Secure Event Input checker.
@MainActor
final class LiveTextInsertionEnvironmentChecker: TextInsertionEnvironmentChecking {
    private nonisolated static let axMessagingTimeoutSeconds: Float = 0.20

    private nonisolated static let nonEditableRoles: Set<String> = [
        kAXButtonRole as String,
        kAXCheckBoxRole as String,
        kAXRadioButtonRole as String,
        kAXSliderRole as String,
        kAXMenuItemRole as String,
        kAXMenuRole as String,
        kAXToolbarRole as String,
        kAXTabGroupRole as String,
        kAXListRole as String,
        kAXOutlineRole as String,
        kAXTableRole as String,
        kAXImageRole as String,
        kAXScrollBarRole as String,
        kAXWindowRole as String,
        kAXApplicationRole as String
    ]

    private nonisolated static let editableRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField",
        "AXWebArea"
    ]

    private nonisolated static let containerRoles: Set<String> = [
        kAXWindowRole as String,
        kAXApplicationRole as String
    ]

    private nonisolated static let editableRoleDescriptionKeywords: [String] = [
        "text", "edit", "search", "prompt", "message", "input", "editor", "composer"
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
        // Avoid calling AXUIElement* on our own process from a background thread (AppKit/HIToolbox SIGTRAP).
        let frontmost = NSWorkspace.shared.frontmostApplication
        let frontmostPID = frontmost?.processIdentifier
        let frontmostBundleID = frontmost?.bundleIdentifier
        if frontmostPID == ProcessInfo.processInfo.processIdentifier {
            return Self.inspectFocusedElementOffMainActor(targetPID: frontmostPID, bundleID: frontmostBundleID)
        }
        return await Task.detached(priority: .userInitiated) {
            Self.inspectFocusedElementOffMainActor(targetPID: frontmostPID, bundleID: frontmostBundleID)
        }.value
    }

    private nonisolated static func inspectFocusedElementOffMainActor(
        targetPID: pid_t?,
        bundleID: String?
    ) -> FocusedElementCheckResult {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, axMessagingTimeoutSeconds)

        var focusedValue: CFTypeRef?
        var error = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )

        // Electron / SwiftUI / WebView apps (e.g. ChatGPT `com.openai.codex`) sometimes return an error
        // or a top-level window/app container on the system-wide AX object while exposing the real
        // focused element on the app's AXUIElement or its focused window.
        let shouldTryAppFallback: Bool
        if error != .success {
            shouldTryAppFallback = true
        } else if let element = axElement(from: focusedValue),
                  let role = copyStringAttribute(kAXRoleAttribute as CFString, from: element),
                  containerRoles.contains(role) {
            shouldTryAppFallback = true
        } else {
            shouldTryAppFallback = false
        }

        if shouldTryAppFallback, let targetPID {
            let appElement = AXUIElementCreateApplication(targetPID)
            AXUIElementSetMessagingTimeout(appElement, axMessagingTimeoutSeconds)

            var appFocusedValue: CFTypeRef?
            let appError = AXUIElementCopyAttributeValue(
                appElement,
                kAXFocusedUIElementAttribute as CFString,
                &appFocusedValue
            )

            if appError == .success, let element = axElement(from: appFocusedValue) {
                let role = copyStringAttribute(kAXRoleAttribute as CFString, from: element)
                if role.map({ !containerRoles.contains($0) }) ?? true {
                    focusedValue = appFocusedValue
                    error = .success
                } else if let windowFocused = copyFocusedElementFromFocusedWindow(of: appElement) {
                    focusedValue = windowFocused
                    error = .success
                } else if error != .success {
                    focusedValue = appFocusedValue
                    error = .success
                }
            } else if let windowFocused = copyFocusedElementFromFocusedWindow(of: appElement) {
                focusedValue = windowFocused
                error = .success
            } else if error != .success {
                error = appError
            }
        }

        switch error {
        case .apiDisabled:
            return .accessibilityDenied
        case .noValue:
            // Verified live on /Applications/ChatGPT.app (`com.openai.codex`):
            // Codex Framework / Electron returns kAXErrorNoValue (-25212) on both systemWide
            // and app AXUIElement even when the prompt composer is actively focused!
            // Allow insertion for known Electron/WebView chat apps while keeping strict
            // `.noFocusedElement` behavior everywhere else (e.g. Finder/Desktop).
            if let bundleID,
               TextInsertionService.pastePreferredBundleIDPrefixes.contains(where: { bundleID.hasPrefix($0) }) {
                return .editableOrAllowed
            }
            return .noFocusedElement
        case .cannotComplete:
            return .editableOrAllowed
        case .success:
            break
        default:
            return .editableOrAllowed
        }

        guard let focusedElement = axElement(from: focusedValue) else {
            if let bundleID,
               TextInsertionService.pastePreferredBundleIDPrefixes.contains(where: { bundleID.hasPrefix($0) }) {
                return .editableOrAllowed
            }
            return .noFocusedElement
        }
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
                // On ChatGPT (`com.openai.codex`), the focused window container (`AXWindow`) can be
                // reported when the embedded Chromium composer doesn't expose its own AX node.
                if containerRoles.contains(role),
                   let bundleID,
                   TextInsertionService.pastePreferredBundleIDPrefixes.contains(where: { bundleID.hasPrefix($0) }) {
                    return .editableOrAllowed
                }
                return .nonEditableElement
            }
            if editableRoles.contains(role) {
                return .editableOrAllowed
            }
            // For Electron / SwiftUI / WebView container roles (e.g. ChatGPT's contenteditable AXGroup),
            // check the broader set of Chromium/WebKit/AppKit editability signals.
            if isElementEditable(focusedElement) {
                return .editableOrAllowed
            }
            return .nonEditableElement
        }

        return .editableOrAllowed
    }

    private nonisolated static func axElement(from value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private nonisolated static func copyFocusedElementFromFocusedWindow(of appElement: AXUIElement) -> AXUIElement? {
        var windowValue: CFTypeRef?
        let windowError = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            &windowValue
        )
        guard windowError == .success, let windowElement = axElement(from: windowValue) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(windowElement, axMessagingTimeoutSeconds)

        var childValue: CFTypeRef?
        let childError = AXUIElementCopyAttributeValue(
            windowElement,
            kAXFocusedUIElementAttribute as CFString,
            &childValue
        )
        guard childError == .success else {
            return nil
        }
        return axElement(from: childValue)
    }

    private nonisolated static func isElementEditable(_ element: AXUIElement) -> Bool {
        if isAttributeSettable(kAXSelectedTextAttribute as CFString, on: element)
            || isAttributeSettable(kAXValueAttribute as CFString, on: element)
            || isAttributeSettable(kAXSelectedTextRangeAttribute as CFString, on: element) {
            return true
        }
        if copyBoolAttribute("AXEditable" as CFString, from: element) == true {
            return true
        }
        if hasAttribute(kAXInsertionPointLineNumberAttribute as CFString, on: element)
            || hasAttribute(kAXSelectedTextRangeAttribute as CFString, on: element)
            || hasAttribute(kAXNumberOfCharactersAttribute as CFString, on: element) {
            return true
        }
        if let roleDesc = copyStringAttribute(kAXRoleDescriptionAttribute as CFString, from: element)?.lowercased(),
           editableRoleDescriptionKeywords.contains(where: { roleDesc.contains($0) }) {
            return true
        }
        return false
    }

    private nonisolated static func hasAttribute(_ attribute: CFString, on element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        return error == .success && value != nil
    }

    private nonisolated static func copyBoolAttribute(_ attribute: CFString, from element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard error == .success, let boolValue = value as? Bool else {
            return nil
        }
        return boolValue
    }

    private nonisolated static func isAttributeSettable(_ attribute: CFString, on element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        let error = AXUIElementIsAttributeSettable(element, attribute, &settable)
        return error == .success && settable.boolValue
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
                if overflow || newTotal > maxTotalBytes {
                    // Abort full snapshot rather than storing a partial/corrupted item that would
                    // clobber large clipboard data (e.g. TIFF/PDF) upon restore.
                    return PasteboardSnapshot(changeCount: capturedChangeCount, items: [], isComplete: false)
                }
                totalBytes = newTotal
                representations.append(PasteboardRepresentation(type: type, data: data))
            }
            if !representations.isEmpty {
                capturedItems.append(PasteboardItemSnapshot(representations: representations))
            }
        }

        return PasteboardSnapshot(changeCount: capturedChangeCount, items: capturedItems, isComplete: true)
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
        guard snapshot.isComplete else {
            return false
        }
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
        if let currentSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() {
            if let keyCode = virtualKeyCode(for: "v", in: currentSource, modifierKeyState: 1) {
                return keyCode
            }
            if let keyCode = virtualKeyCode(for: "v", in: currentSource, modifierKeyState: 0) {
                return keyCode
            }
        }

        if let asciiSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            if let keyCode = virtualKeyCode(for: "v", in: asciiSource, modifierKeyState: 1) {
                return keyCode
            }
            if let keyCode = virtualKeyCode(for: "v", in: asciiSource, modifierKeyState: 0) {
                return keyCode
            }
        }

        return Self.ansiVKeyCode
    }

    private func virtualKeyCode(
        for targetCharacter: String,
        in inputSource: TISInputSource,
        modifierKeyState: UInt32
    ) -> CGKeyCode? {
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
                    modifierKeyState,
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

/// Posts isolated `⌘V` key sequences via `CGEventSource(stateID: .privateState)` with explicit
/// `kVK_Command` press/release, hold pacing, and a brief wait for toggle-hotkey modifiers to lift.
@MainActor
final class LivePasteEventPoster: PasteEventPosting {
    private static let commandKeyCode = CGKeyCode(kVK_Command)
    private static let conflictingModifierFlags: CGEventFlags = [.maskAlternate, .maskControl, .maskShift]
    private static let maxModifierWaitDuration: Duration = .milliseconds(150)
    private static let modifierPollInterval: Duration = .milliseconds(10)
    private static let commandLeadDelay: Duration = .milliseconds(12)
    private static let keyDownHoldDelay: Duration = .milliseconds(12)
    private static let commandReleaseDelay: Duration = .milliseconds(80)

    func postPasteShortcut(virtualKeyCode: CGKeyCode, userData: Int64) -> Bool {
        guard let events = makePasteChordEvents(virtualKeyCode: virtualKeyCode, userData: userData) else {
            return false
        }
        events.cmdDown.post(tap: .cghidEventTap)
        events.keyDown.post(tap: .cghidEventTap)
        events.keyUp.post(tap: .cghidEventTap)
        events.cmdUp.post(tap: .cghidEventTap)
        return true
    }

    func postPasteShortcutAsync(virtualKeyCode: CGKeyCode, userData: Int64) async -> Bool {
        await postPasteShortcutAsync(virtualKeyCode: virtualKeyCode, userData: userData, shouldProceed: nil)
    }

    func postPasteShortcutAsync(
        virtualKeyCode: CGKeyCode,
        userData: Int64,
        shouldProceed: (@MainActor () -> Bool)?
    ) async -> Bool {
        await waitForConflictingModifiersToRelease()

        if let shouldProceed, !shouldProceed() {
            return false
        }

        guard let events = makePasteChordEvents(virtualKeyCode: virtualKeyCode, userData: userData) else {
            return false
        }
        events.cmdDown.post(tap: .cghidEventTap)
        try? await Task.sleep(for: Self.commandLeadDelay)
        events.keyDown.post(tap: .cghidEventTap)
        try? await Task.sleep(for: Self.keyDownHoldDelay)
        events.keyUp.post(tap: .cghidEventTap)
        try? await Task.sleep(for: Self.commandReleaseDelay)
        events.cmdUp.post(tap: .cghidEventTap)
        return true
    }

    private func makePasteChordEvents(
        virtualKeyCode: CGKeyCode,
        userData: Int64
    ) -> (source: CGEventSource, cmdDown: CGEvent, keyDown: CGEvent, keyUp: CGEvent, cmdUp: CGEvent)? {
        guard let source = CGEventSource(stateID: .privateState),
              let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: Self.commandKeyCode, keyDown: true),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: virtualKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: virtualKeyCode, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: Self.commandKeyCode, keyDown: false) else {
            return nil
        }

        cmdDown.flags = .maskCommand
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        cmdUp.flags = []

        for event in [cmdDown, keyDown, keyUp, cmdUp] {
            event.setIntegerValueField(.eventSourceUserData, value: userData)
        }
        return (source, cmdDown, keyDown, keyUp, cmdUp)
    }

    private func waitForConflictingModifiersToRelease() async {
        let clock = ContinuousClock()
        let deadline = clock.now + Self.maxModifierWaitDuration
        while clock.now < deadline {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            if flags.intersection(Self.conflictingModifierFlags).isEmpty {
                return
            }
            try? await Task.sleep(for: Self.modifierPollInterval)
        }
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

    func postBackspaceAsync(count: Int, userData: Int64) async -> Bool {
        guard count > 0 else { return true }
        guard let source = CGEventSource(stateID: .privateState) else {
            return false
        }

        let deleteKeyCode = CGKeyCode(kVK_Delete) // 0x33
        for index in 0..<count {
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
            if count > 1 && index < count - 1 {
                try? await Task.sleep(for: .microseconds(1_500))
            }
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

/// Inserts transcribed text into the target app using transient pasteboard + layout-aware `⌘V`
/// with `changeCount`-guarded clipboard restoration and safe failure/fallback paths.
@MainActor
final class TextInsertionService: TextInserting {
    /// Magic user-data tag (`"HUSH"`) attached to synthetic `⌘V` events so hotkey monitors ignore them.
    static let syntheticPasteUserData: Int64 = 0x4855_5348
    /// Maximum total memory (64 MB) eagerly captured from the pasteboard prior to transient paste.
    static let maxSnapshotBytes: Int = 64 * 1024 * 1024
    /// Maximum UTF-16 code units per `CGEventKeyboardSetUnicodeString` call.
    static let maxLiveUnicodeChunkUTF16Units: Int = 16
    /// Character threshold above which `applyIncrementalDelta` switches to transient `⌘V`.
    static let liveTypingPasteFallbackThreshold: Int = 80
    /// Default delay after writing the clipboard and before posting `⌘V` (matches Handy's 60ms default).
    static let defaultPrePasteDelay: Duration = .milliseconds(60)
    /// Default grace window before restoring a transient clipboard snapshot after `⌘V`.
    static let defaultRestoreGraceDuration: Duration = .milliseconds(400)
    /// Apps where synthetic `CGEvent` Unicode strings (`virtualKey: 0`) are ignored or dropped
    /// (e.g. ChatGPT desktop `com.openai.codex`, ChatGPT Classic `com.openai.chat`, Electron chat apps),
    /// so transient `⌘V` is used for live inserts.
    nonisolated static let pastePreferredBundleIDPrefixes: [String] = [
        "com.openai.codex",
        "com.openai.chat",
        "com.anthropic.claudefordesktop",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
        "notion.id",
        "com.linear",
        "com.figma.Desktop",
        "com.electron."
    ]

    func shouldUseTransientPasteForLiveInsert(expectedTarget: TargetAppSnapshot?) -> Bool {
        guard let bundleID = expectedTarget?.bundleIdentifier ?? frontmostAppProvider.frontmostApplication()?.bundleIdentifier else {
            return false
        }
        return Self.pastePreferredBundleIDPrefixes.contains { bundleID.hasPrefix($0) }
    }

    private struct PendingRestore {
        let token: UUID
        let expectedChangeCount: Int
        let snapshot: PasteboardSnapshot
    }

    private let environmentChecker: any TextInsertionEnvironmentChecking
    private let frontmostAppProvider: any FrontmostApplicationProviding
    private let pasteboard: any PasteboardAccessing
    private let keyCodeResolver: any PasteKeyCodeResolving
    private let pasteEventPoster: any PasteEventPosting
    private let liveDeltaSender: any LiveDeltaSending
    private let prePasteDelay: Duration
    private let restoreGraceDuration: Duration

    private var pendingRestore: PendingRestore?
    private var pendingRestoreTask: Task<Void, Never>?
    private var isPasteOperationInFlight: Bool = false
    private var pasteWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        environmentChecker: any TextInsertionEnvironmentChecking = LiveTextInsertionEnvironmentChecker(),
        frontmostAppProvider: any FrontmostApplicationProviding = LiveFrontmostApplicationProvider(),
        pasteboard: any PasteboardAccessing = LivePasteboardAdapter(),
        keyCodeResolver: any PasteKeyCodeResolving = LivePasteKeyCodeResolver(),
        pasteEventPoster: any PasteEventPosting = LivePasteEventPoster(),
        prePasteDelay: Duration = TextInsertionService.defaultPrePasteDelay,
        restoreGraceDuration: Duration = TextInsertionService.defaultRestoreGraceDuration,
        liveDeltaSender: any LiveDeltaSending = LiveDeltaSender()
    ) {
        self.environmentChecker = environmentChecker
        self.frontmostAppProvider = frontmostAppProvider
        self.pasteboard = pasteboard
        self.keyCodeResolver = keyCodeResolver
        self.pasteEventPoster = pasteEventPoster
        self.prePasteDelay = prePasteDelay
        self.restoreGraceDuration = restoreGraceDuration
        self.liveDeltaSender = liveDeltaSender
    }

    func captureTargetApp() -> TargetAppSnapshot? {
        frontmostAppProvider.frontmostApplication()
    }

    @discardableResult
    func copyTextPermanently(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        pendingRestoreTask?.cancel()
        pendingRestoreTask = nil
        pendingRestore = nil
        return pasteboard.writePersistentString(text)
    }

    func clearLockedTarget() {}

    func verifyCommittedSpanIntact(_ expectedText: String, expectedTarget: TargetAppSnapshot?) async -> Bool? {
        nil
    }

    func insert(_ text: String, expectedTarget: TargetAppSnapshot?) async -> TextInsertionOutcome {
        await insert(text, expectedTarget: expectedTarget, persistClipboard: false)
    }

    func insert(_ text: String, expectedTarget: TargetAppSnapshot?, persistClipboard: Bool) async -> TextInsertionOutcome {
        await withSerializedPaste {
            await performInsert(text, expectedTarget: expectedTarget, persistClipboard: persistClipboard)
        }
    }

    private func performInsert(_ text: String, expectedTarget: TargetAppSnapshot?, persistClipboard: Bool) async -> TextInsertionOutcome {
        flushPendingRestore()

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failed(.emptyText)
        }

        guard let currentFrontmost = frontmostAppProvider.frontmostApplication() else {
            return .failed(.targetAppUnavailable)
        }

        if let expectedTarget, expectedTarget.processIdentifier != currentFrontmost.processIdentifier {
            return .failed(.focusChanged)
        }

        let targetToVerify = expectedTarget ?? currentFrontmost

        if environmentChecker.isSecureEventInputEnabled() {
            return .failed(.secureEventInputActive)
        }

        guard environmentChecker.isAccessibilityTrusted() else {
            return copyPersistentlyToClipboard(text, fallbackReason: .accessibilityDenied)
        }

        guard environmentChecker.isPostEventAuthorized() else {
            return copyPersistentlyToClipboard(text, fallbackReason: .postEventDenied)
        }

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

        // Re-verify target app and Secure Event Input after async AX inspection.
        if let abortReason = checkPasteSafety(expectedTarget: targetToVerify) {
            return .failed(abortReason)
        }

        let snapshot = pasteboard.captureSnapshot(maxTotalBytes: Self.maxSnapshotBytes)

        let wrote = persistClipboard ? pasteboard.writePersistentString(text) : pasteboard.writeTransientString(text)
        guard wrote else {
            if snapshot.isComplete {
                pasteboard.restoreSnapshot(snapshot)
            }
            return .failed(.clipboardWriteFailed)
        }

        let expectedChangeCount = pasteboard.changeCount
        if prePasteDelay > .zero {
            try? await Task.sleep(for: prePasteDelay)
        }

        if let abortReason = checkPasteSafety(expectedTarget: targetToVerify) {
            if !persistClipboard && snapshot.isComplete && pasteboard.changeCount == expectedChangeCount {
                pasteboard.restoreSnapshot(snapshot)
            }
            return .failed(abortReason)
        }

        let pasteKeyCode = keyCodeResolver.resolvePasteVirtualKeyCode()
        var abortedBySafetyCheck: TextInsertionFailureReason?

        guard await pasteEventPoster.postPasteShortcutAsync(
            virtualKeyCode: pasteKeyCode,
            userData: Self.syntheticPasteUserData,
            shouldProceed: { [weak self] in
                guard let self else { return false }
                if let reason = self.checkPasteSafety(expectedTarget: targetToVerify) {
                    abortedBySafetyCheck = reason
                    return false
                }
                return true
            }
        ) else {
            if let abortedBySafetyCheck {
                if !persistClipboard && snapshot.isComplete && pasteboard.changeCount == expectedChangeCount {
                    pasteboard.restoreSnapshot(snapshot)
                }
                return .failed(abortedBySafetyCheck)
            }
            if !persistClipboard {
                guard pasteboard.writePersistentString(text) else {
                    if snapshot.isComplete {
                        pasteboard.restoreSnapshot(snapshot)
                    }
                    return .failed(.clipboardWriteFailed)
                }
            }
            return .copiedToClipboard(.pasteEventFailed)
        }

        if !persistClipboard {
            await scheduleAndAwaitClipboardRestore(
                expectedChangeCount: expectedChangeCount,
                snapshot: snapshot
            )
        }

        return .pasted
    }

    func canTypeLiveAtCursor(expectedTarget: TargetAppSnapshot?) async -> Bool {
        guard isTargetAndBasicPermissionsValid(expectedTarget: expectedTarget) else {
            return false
        }

        let elementStatus = await environmentChecker.inspectFocusedElement()
        guard elementStatus == .editableOrAllowed else {
            return false
        }

        // Re-verify frontmost target and Secure Input after async AX inspection.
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

        guard await canTypeLiveAtCursor(expectedTarget: expectedTarget) else {
            return false
        }

        if safeEraseCount > 0 {
            guard await liveDeltaSender.postBackspaceAsync(
                count: safeEraseCount,
                userData: Self.syntheticPasteUserData
            ) else {
                return false
            }
        }

        guard !insertText.isEmpty else {
            return true
        }

        if insertText.contains("\n")
            || insertText.count > Self.liveTypingPasteFallbackThreshold
            || shouldUseTransientPasteForLiveInsert(expectedTarget: expectedTarget) {
            return await pasteTransientForLiveDelta(insertText, expectedTarget: expectedTarget)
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
        guard isTargetAndBasicPermissionsValid(expectedTarget: expectedTarget) else {
            return
        }

        _ = await liveDeltaSender.postBackspaceAsync(count: count, userData: Self.syntheticPasteUserData)
    }

    func stopAndCleanUp() {
        flushPendingRestore()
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

    private func withSerializedPaste<T>(_ operation: () async -> T) async -> T {
        while isPasteOperationInFlight {
            await withCheckedContinuation { continuation in
                pasteWaiters.append(continuation)
            }
        }
        isPasteOperationInFlight = true
        defer {
            isPasteOperationInFlight = false
            if !pasteWaiters.isEmpty {
                let next = pasteWaiters.removeFirst()
                next.resume()
            }
        }
        return await operation()
    }

    private func checkPasteSafety(expectedTarget: TargetAppSnapshot?) -> TextInsertionFailureReason? {
        guard let currentFrontmost = frontmostAppProvider.frontmostApplication() else {
            return .targetAppUnavailable
        }
        if let expectedTarget, expectedTarget.processIdentifier != currentFrontmost.processIdentifier {
            return .focusChanged
        }
        if environmentChecker.isSecureEventInputEnabled() {
            return .secureEventInputActive
        }
        return nil
    }

    private func pasteTransientForLiveDelta(_ text: String, expectedTarget: TargetAppSnapshot?) async -> Bool {
        await withSerializedPaste {
            flushPendingRestore()

            let initialTarget = expectedTarget ?? frontmostAppProvider.frontmostApplication()
            guard checkPasteSafety(expectedTarget: initialTarget) == nil else {
                return false
            }

            let snapshot = pasteboard.captureSnapshot(maxTotalBytes: Self.maxSnapshotBytes)
            guard pasteboard.writeTransientString(text) else {
                if snapshot.isComplete {
                    pasteboard.restoreSnapshot(snapshot)
                }
                return false
            }

            let expectedChangeCount = pasteboard.changeCount
            if prePasteDelay > .zero {
                try? await Task.sleep(for: prePasteDelay)
            }

            guard checkPasteSafety(expectedTarget: initialTarget) == nil else {
                if snapshot.isComplete && pasteboard.changeCount == expectedChangeCount {
                    pasteboard.restoreSnapshot(snapshot)
                }
                return false
            }

            let pasteKeyCode = keyCodeResolver.resolvePasteVirtualKeyCode()

            guard await pasteEventPoster.postPasteShortcutAsync(
                virtualKeyCode: pasteKeyCode,
                userData: Self.syntheticPasteUserData,
                shouldProceed: { [weak self] in
                    guard let self else { return false }
                    return self.checkPasteSafety(expectedTarget: initialTarget) == nil
                }
            ) else {
                if snapshot.isComplete && pasteboard.changeCount == expectedChangeCount {
                    pasteboard.restoreSnapshot(snapshot)
                }
                return false
            }

            await scheduleAndAwaitClipboardRestore(
                expectedChangeCount: expectedChangeCount,
                snapshot: snapshot
            )
            return true
        }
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
        guard pending.snapshot.isComplete else {
            return
        }
        guard pasteboard.changeCount == pending.expectedChangeCount else {
            return
        }
        pasteboard.restoreSnapshot(pending.snapshot)
    }
}

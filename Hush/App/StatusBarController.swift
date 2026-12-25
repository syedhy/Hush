import AppKit
import Observation
import os

/// Manages Hush's persistent menu-bar item (`NSStatusItem`) and its native `NSMenu`.
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate, AppResource {
    private let appState: AppState
    private let onOpenMainWindow: () -> Void
    private let onOpenSettings: () -> Void
    private let onQuit: () -> Void

    private var statusItem: NSStatusItem?
    private var observationTask: Task<Void, Never>?

    private final class ObservationSignal: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: nil)

        @MainActor
        func wait(setup: @MainActor () -> Void) async -> Bool {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let shouldResumeImmediately = lock.withLock { current -> Bool in
                        if Task.isCancelled {
                            return true
                        }
                        current = continuation
                        return false
                    }
                    if shouldResumeImmediately {
                        continuation.resume(returning: false)
                        return
                    }
                    setup()
                }
            } onCancel: {
                self.resume(false)
            }
        }

        func resume(_ didChange: Bool) {
            let pending = lock.withLock { current -> CheckedContinuation<Bool, Never>? in
                let continuation = current
                current = nil
                return continuation
            }
            pending?.resume(returning: didChange)
        }
    }

    private let statusSummaryItem: NSMenuItem = {
        let item = NSMenuItem(title: "Hush — Ready", action: nil, keyEquivalent: "")
        item.image = StatusBarController.menuSymbol("waveform", accessibilityLabel: "Hush Status")
        item.toolTip = "Ready — Press your dictation shortcut to start or finish · Esc to cancel & copy"
        return item
    }()

    private lazy var copyLastTranscriptItem: NSMenuItem = {
        let item = NSMenuItem(
            title: "Copy Last Transcript",
            action: #selector(handleCopyLastTranscript),
            keyEquivalent: ""
        )
        item.target = self
        item.image = Self.menuSymbol("doc.on.clipboard", accessibilityLabel: "Copy Last Transcript")
        return item
    }()

    private lazy var textCleanupToggleItem: NSMenuItem = {
        let item = NSMenuItem(
            title: "Text Cleanup",
            action: #selector(handleToggleTextCleanup),
            keyEquivalent: ""
        )
        item.target = self
        item.image = Self.menuSymbol("sparkles", accessibilityLabel: "Text Cleanup")
        item.toolTip = "Toggle smart formatting and context correction"
        return item
    }()

    private lazy var refreshShortcutItem: NSMenuItem = {
        let item = NSMenuItem(
            title: "Start Global Shortcut",
            action: #selector(handleRefreshShortcut),
            keyEquivalent: ""
        )
        item.target = self
        item.image = Self.menuSymbol("arrow.clockwise", accessibilityLabel: "Refresh Shortcut")
        return item
    }()

    init(
        appState: AppState,
        onOpenMainWindow: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.appState = appState
        self.onOpenMainWindow = onOpenMainWindow
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        super.init()
    }

    deinit {
        observationTask?.cancel()
    }

    func install() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = buildMenu()
        self.statusItem = item
        updateStatusBarAppearance()
        startObservingState()
    }

    func stopAndCleanUp() {
        observationTask?.cancel()
        observationTask = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    /// Exposed for unit testing menu structure without requiring UI interaction.
    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        statusSummaryItem.isEnabled = false
        menu.addItem(statusSummaryItem)

        menu.addItem(.separator())

        menu.addItem(copyLastTranscriptItem)
        menu.addItem(textCleanupToggleItem)
        menu.addItem(refreshShortcutItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "Open Hush", action: #selector(handleOpenMainWindow), keyEquivalent: "")
        openItem.target = self
        openItem.image = Self.menuSymbol("macwindow", accessibilityLabel: "Open Hush")
        menu.addItem(openItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.image = Self.menuSymbol("gearshape", accessibilityLabel: "Settings")
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Hush", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        quitItem.image = Self.menuSymbol("power", accessibilityLabel: "Quit Hush")
        menu.addItem(quitItem)

        syncMenuItemStates()
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        syncMenuItemStates()
        updateStatusBarAppearance()
    }

    func syncMenuItemStates() {
        statusSummaryItem.title = currentSummaryTitle()
        statusSummaryItem.image = Self.menuSymbol(
            statusIconDescriptor().symbolName,
            accessibilityLabel: "Hush Status"
        )
        let hasLastDictation = appState.lastDictation != nil
        copyLastTranscriptItem.isEnabled = hasLastDictation
        statusSummaryItem.toolTip = "\(currentSummaryTitle()) — Press \(appState.primaryHotkeyBinding.displayString) to start or finish · Esc to cancel & copy"
        textCleanupToggleItem.state = appState.isCleanupEnabled ? .on : .off

        switch appState.hotkeyService.state {
        case .active:
            refreshShortcutItem.title = "Refresh Shortcut & Permissions"
        case .stopped, .permissionRequired, .failed:
            refreshShortcutItem.title = "Start Global Shortcut"
        }
    }

    func updateStatusBarAppearance() {
        guard let button = statusItem?.button else { return }
        let descriptor = statusIconDescriptor()
        if let customIcon = descriptor.useCustomTemplate ? Self.customMenuBarIcon() : nil {
            button.image = customIcon
        } else {
            let image = NSImage(systemSymbolName: descriptor.symbolName, accessibilityDescription: "Hush")
            image?.isTemplate = true
            button.image = image
        }
        button.toolTip = descriptor.tooltip
    }

    private func startObservingState() {
        observationTask?.cancel()
        observationTask = Task { @MainActor [weak self] in
            let signal = ObservationSignal()
            while !Task.isCancelled {
                guard let self else { break }
                let didChange = await signal.wait {
                    self.trackObservedProperties {
                        signal.resume(true)
                    }
                }
                guard didChange, !Task.isCancelled else { break }
                self.updateStatusBarAppearance()
            }
        }
    }

    private func trackObservedProperties(onChange: @escaping @Sendable () -> Void) {
        withObservationTracking {
            _ = appState.dictationCoordinator.state
            _ = appState.hotkeyService.state
            _ = appState.speechEngineState
            _ = appState.permissionsService.isMicrophoneAuthorized
            _ = appState.permissionsService.isAccessibilityTrusted
            _ = appState.permissionsService.hasInputMonitoringAccess
            _ = appState.isMainWindowOpen
            _ = appState.isTerminating
            _ = appState.lastDictation
            _ = appState.primaryHotkeyBinding
        } onChange: {
            onChange()
        }
    }

    private func currentSummaryTitle() -> String {
        switch appState.dictationCoordinator.state {
        case .arming:
            return "Hush — Starting Mic…"
        case .listening:
            return "Hush — Listening…"
        case .processing:
            return "Hush — Finishing…"
        case .inserting:
            return "Hush — Typing…"
        case .idle, .notice:
            return "Hush — \(appState.status.label)"
        }
    }

    private func statusIconDescriptor() -> (symbolName: String, tooltip: String, useCustomTemplate: Bool) {
        let shortcut = appState.primaryHotkeyBinding.displayString
        switch appState.dictationCoordinator.state {
        case .arming:
            return ("waveform.circle.fill", "Hush — Starting Microphone…", true)
        case .listening:
            return ("waveform.circle.fill", "Hush — Listening (Press \(shortcut) to finish · Esc to cancel & copy)", true)
        case .processing, .inserting:
            return ("waveform.circle.fill", "Hush — Finishing…", true)
        case .idle, .notice:
            if !appState.permissionsService.isMicrophoneAuthorized || !appState.permissionsService.isAccessibilityTrusted {
                return ("exclamationmark.triangle", "Hush — Permissions Needed for \(shortcut)", false)
            }

            switch appState.hotkeyService.state {
            case .permissionRequired:
                return ("exclamationmark.triangle", "Hush — Accessibility Permission Needed for \(shortcut)", false)
            case .failed:
                return ("exclamationmark.triangle", "Hush — Global Shortcut Unavailable", false)
            case .stopped:
                return ("exclamationmark.triangle", "Hush — Global Shortcut Stopped", false)
            case .active:
                switch appState.speechEngineState {
                case .loading:
                    return ("waveform", "Hush — Preparing Voice Model…", true)
                case .failed:
                    return ("exclamationmark.triangle", "Hush — Voice Model Unavailable", false)
                case .unloaded, .ready, .transcribing:
                    return ("waveform", "Ready — Press \(shortcut) to start or finish · Esc to cancel & copy", true)
                }
            }
        }
    }

    private static func customMenuBarIcon() -> NSImage? {
        guard let image = NSImage(named: "MenuBarIcon") else { return nil }
        let sized = (image.copy() as? NSImage) ?? image
        sized.size = NSSize(width: 18, height: 18)
        sized.isTemplate = true
        return sized
    }

    private static func menuSymbol(_ name: String, accessibilityLabel: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityLabel)
        image?.isTemplate = true
        return image
    }

    @objc private func handleCopyLastTranscript() {
        appState.copyLastDictationToClipboard()
    }

    @objc private func handleToggleTextCleanup() {
        appState.isCleanupEnabled.toggle()
        syncMenuItemStates()
    }

    @objc private func handleRefreshShortcut() {
        appState.refreshPermissionsAndHotkey()
        syncMenuItemStates()
        updateStatusBarAppearance()
    }

    @objc private func handleOpenMainWindow() {
        onOpenMainWindow()
    }

    @objc private func handleOpenSettings() {
        onOpenSettings()
    }

    @objc private func handleQuit() {
        onQuit()
    }
}

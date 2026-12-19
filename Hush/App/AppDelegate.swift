import AppKit

/// Coordinates macOS application lifecycle: keeps Hush alive after `⌘W` closes the main window,
/// reopens the window from the menu bar or Dock, starts dictation pipelines safely, and tears down
/// resources cleanly on `⌘Q`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState: AppState = {
        let speechEngine: any SpeechEngine = FluidAudioSpeechEngine()
        return AppState(speechEngine: speechEngine)
    }()

    private var statusBarController: StatusBarController?
    private var openMainWindowAction: (() -> Void)?
    private var openSettingsAction: (() -> Void)?
    private var isObservingWindowLifecycle = false
    private var hasCompletedEngineUnload = false
    private var isUnloadingForTermination = false
    private(set) var isExplicitQuitRequested = false

    func registerWindowActions(
        openMainWindow: @escaping () -> Void,
        openSettings: @escaping () -> Void
    ) {
        self.openMainWindowAction = openMainWindow
        self.openSettingsAction = openSettings
    }

    /// Marks an intentional quit initiated from the menu bar (`Quit Hush`) and terminates macOS app execution.
    func requestExplicitQuit() {
        isExplicitQuitRequested = true
        NSApp.terminate(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = StatusBarController(
            appState: appState,
            onOpenMainWindow: { [weak self] in
                self?.openMainWindow()
            },
            onOpenSettings: { [weak self] in
                self?.openSettings()
            },
            onQuit: { [weak self] in
                self?.requestExplicitQuit()
            }
        )
        controller.install()

        // Register in dependency order so reverse teardown stops coordinator & hotkey first,
        // flushes clipboard restore & audio capture, then dismisses HUD and status bar.
        appState.registerResource(controller)
        appState.registerResource(appState.hudController)
        appState.registerResource(appState.textInsertionService)
        appState.registerResource(appState.audioCaptureService)
        appState.registerResource(appState.hotkeyService)
        appState.registerResource(appState.dictationCoordinator)
        self.statusBarController = controller

        appState.dictationCoordinator.start()
        appState.hotkeyService.startIfAuthorized(allowListenOnlyFallback: false)

        _ = appState.modelManager.checkLocalAvailability()
        Task { @MainActor [weak self] in
            await self?.appState.loadSpeechModelsIfReady()
        }
        observeMainWindowLifecycle()
        promptOpenAtLoginIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openMainWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if appState.keepRunningInMenuBar && !isExplicitQuitRequested {
            appState.dictationCoordinator.cancelActiveDictation()
            appState.flushHistory()
            for window in NSApp.windows where window.identifier?.rawValue == "main" {
                window.orderOut(nil)
            }
            appState.isMainWindowOpen = false
        if appState.keepRunningInMenuBar {
            NSApp.setActivationPolicy(.accessory)
        }
            NSApp.setActivationPolicy(.accessory)
            return .terminateCancel
        }

        appState.flushHistory()
        appState.dictationCoordinator.cancelForQuit()
        appState.tearDownResources()

        if hasCompletedEngineUnload || appState.speechEngineState == .unloaded {
            return .terminateNow
        }

        if !isUnloadingForTermination {
            isUnloadingForTermination = true
            Task { @MainActor [weak self] in
                guard let self else {
                    NSApp.reply(toApplicationShouldTerminate: true)
                    return
                }
                await self.appState.unloadSpeechModels()
                self.hasCompletedEngineUnload = true
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if isObservingWindowLifecycle {
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            center.removeObserver(self, name: NSWindow.didBecomeMainNotification, object: nil)
            isObservingWindowLifecycle = false
        }
        appState.flushHistory()
        appState.dictationCoordinator.cancelForQuit()
        appState.tearDownResources()
    }

    func openMainWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if let existing = findMainWindow() {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            appState.isMainWindowOpen = true
        NSApp.setActivationPolicy(.regular)
            return
        }
        openMainWindowAction?()
        appState.isMainWindowOpen = true
        NSApp.setActivationPolicy(.regular)
    }

    func openSettings() {
        NSApp.activate()
        if let openSettingsAction {
            openSettingsAction()
        } else {
            openMainWindow()
            appState.selectedSection = .settings
        }
    }

    private func findMainWindow() -> NSWindow? {
        NSApp.windows.first { window in
            window.identifier?.rawValue == "main"
        }
    }

    private func promptOpenAtLoginIfNeeded() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              appState.shouldPromptOpenAtLogin else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.appState.shouldPromptOpenAtLogin else { return }
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Open Hush at Login?"
            alert.informativeText = "Keep Hush ready in your menu bar whenever you sign in so global dictation works immediately. You can change this anytime in Settings."
            alert.addButton(withTitle: "Open at Login")
            alert.addButton(withTitle: "Not Now")
            let response = alert.runModal()
            self.appState.markOpenAtLoginPrompted()
            if response == .alertFirstButtonReturn {
                self.appState.setOpenAtLogin(true)
            }
        }
    }

    private func observeMainWindowLifecycle() {
        guard !isObservingWindowLifecycle else { return }
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(handleWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleWindowDidBecomeMain(_:)),
            name: NSWindow.didBecomeMainNotification,
            object: nil
        )
        isObservingWindowLifecycle = true
    }

    @objc private func handleWindowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window.identifier?.rawValue == "main" else {
            return
        }
        appState.isMainWindowOpen = false
        if appState.keepRunningInMenuBar {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @objc private func handleWindowDidBecomeMain(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window.identifier?.rawValue == "main" else {
            return
        }
        appState.isMainWindowOpen = true
        NSApp.setActivationPolicy(.regular)
    }
}

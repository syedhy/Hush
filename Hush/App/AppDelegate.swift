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

    func registerWindowActions(
        openMainWindow: @escaping () -> Void,
        openSettings: @escaping () -> Void
    ) {
        self.openMainWindowAction = openMainWindow
        self.openSettingsAction = openSettings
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
            onQuit: {
                NSApp.terminate(nil)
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
        appState.dictationCoordinator.cancelForQuit()
        appState.tearDownResources()
    }

    func openMainWindow() {
        NSApp.activate()
        if let existing = findMainWindow() {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            appState.isMainWindowOpen = true
            return
        }
        openMainWindowAction?()
        appState.isMainWindowOpen = true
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
    }

    @objc private func handleWindowDidBecomeMain(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window.identifier?.rawValue == "main" else {
            return
        }
        appState.isMainWindowOpen = true
    }
}

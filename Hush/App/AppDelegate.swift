import AppKit

/// Coordinates macOS application lifecycle: keeps Hush alive after `⌘W` closes the main window,
/// reopens the window from the menu bar or Dock, and tears down resources cleanly on `⌘Q`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState: AppState = {
        let speechEngine: any SpeechEngine = FluidAudioSpeechEngine()
        return AppState(speechEngine: speechEngine)
    }()

    private var statusBarController: StatusBarController?
    private var openMainWindowAction: (() -> Void)?
    private var openSettingsAction: (() -> Void)?
    private var windowObservers: [any NSObjectProtocol] = []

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
        appState.registerResource(appState.audioCaptureService)
        appState.registerResource(controller)
        self.statusBarController = controller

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

    func applicationWillTerminate(_ notification: Notification) {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
        appState.tearDownResources()
        let speechEngine = appState.speechEngine
        Task {
            await speechEngine.unload()
        }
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
        let center = NotificationCenter.default
        let closeObserver = center.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow,
                  window.identifier?.rawValue == "main" else {
                return
            }
            Task { @MainActor [weak self] in
                self?.appState.isMainWindowOpen = false
            }
        }

        let mainObserver = center.addObserver(
            forName: NSWindow.didBecomeMainNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow,
                  window.identifier?.rawValue == "main" else {
                return
            }
            Task { @MainActor [weak self] in
                self?.appState.isMainWindowOpen = true
            }
        }

        windowObservers = [closeObserver, mainObserver]
    }
}

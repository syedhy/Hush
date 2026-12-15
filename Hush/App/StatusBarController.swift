import AppKit

/// Manages Hush's persistent menu-bar item (`NSStatusItem`) and its native `NSMenu`.
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate, AppResource {
    private let appState: AppState
    private let onOpenMainWindow: () -> Void
    private let onOpenSettings: () -> Void
    private let onQuit: () -> Void

    private var statusItem: NSStatusItem?
    private let statusSummaryItem = NSMenuItem(title: "Hush — Ready", action: nil, keyEquivalent: "")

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

    func install() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Hush")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Hush — Local Dictation"
        }

        item.menu = buildMenu()
        self.statusItem = item
    }

    func stopAndCleanUp() {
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

        let openItem = NSMenuItem(title: "Open Hush", action: #selector(handleOpenMainWindow), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Hush", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        statusSummaryItem.title = "Hush — \(appState.status.label)"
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

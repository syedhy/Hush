import SwiftUI

@main
struct HushApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Hush", id: "main") {
            MainWindowView(appState: appDelegate.appState, appDelegate: appDelegate)
        }
        .defaultSize(width: 780, height: 640)

        Settings {
            SettingsPlaceholderView(appState: appDelegate.appState)
        }
        .defaultSize(width: 860, height: 780)
    }
}

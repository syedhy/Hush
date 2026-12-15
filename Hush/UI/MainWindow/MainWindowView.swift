import SwiftUI

struct MainWindowView: View {
    @Bindable var appState: AppState
    let appDelegate: AppDelegate

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        NavigationSplitView {
            List(NavigationSection.allCases, selection: $appState.selectedSection) { section in
                Label(section.title, systemImage: section.systemImage)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 240)
        } detail: {
            switch appState.selectedSection {
            case .overview:
                OverviewView(appState: appState)
            case .diagnostics:
                DiagnosticsView(appState: appState)
            case .history:
                HistoryPlaceholderView()
            case .settings:
                SettingsPlaceholderView()
            }
        }
        .frame(minWidth: 680, minHeight: 440)
        .onAppear {
            appDelegate.registerWindowActions(
                openMainWindow: {
                    openWindow(id: "main")
                },
                openSettings: {
                    openSettings()
                }
            )
            appState.isMainWindowOpen = true
        }
    }
}

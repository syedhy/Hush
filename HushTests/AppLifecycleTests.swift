import AppKit
import XCTest
@testable import Hush

@MainActor
private final class MockAppResource: AppResource {
    private let id: String
    private let onStop: (String) -> Void

    init(id: String, onStop: @escaping (String) -> Void) {
        self.id = id
        self.onStop = onStop
    }

    func stopAndCleanUp() {
        onStop(id)
    }
}

@MainActor
final class AppLifecycleTests: XCTestCase {
    func testInitialAppState() {
        let state = AppState()

        XCTAssertEqual(state.selectedSection, .overview)
        XCTAssertTrue(state.isMainWindowOpen)
        XCTAssertEqual(state.status, .ready)
        XCTAssertFalse(state.isTerminating)
    }

    func testBackgroundStatusWhenMainWindowCloses() {
        let state = AppState()
        state.isMainWindowOpen = false

        XCTAssertEqual(state.status, .backgroundActive)
        XCTAssertEqual(state.status.label, "Running in Background")
    }

    func testResourceRegistrationAndReverseTeardown() {
        let state = AppState()
        var stopped: [String] = []

        let first = MockAppResource(id: "first") { stopped.append($0) }
        let second = MockAppResource(id: "second") { stopped.append($0) }

        state.registerResource(first)
        state.registerResource(first) // duplicate identity ignored
        state.registerResource(second)

        XCTAssertEqual(state.registeredResources.count, 2)

        state.tearDownResources()

        XCTAssertTrue(state.isTerminating)
        XCTAssertEqual(state.status, .terminating)
        XCTAssertEqual(stopped, ["second", "first"])
        XCTAssertTrue(state.registeredResources.isEmpty)

        // Idempotent second call
        state.tearDownResources()
        XCTAssertEqual(stopped, ["second", "first"])
    }

    func testApplicationDoesNotTerminateAfterLastWindowClosed() {
        let delegate = AppDelegate()
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }

    func testStatusBarMenuStructureAndStatusUpdate() {
        let state = AppState()
        let controller = StatusBarController(
            appState: state,
            onOpenMainWindow: {},
            onOpenSettings: {},
            onQuit: {}
        )

        let menu = controller.buildMenu()
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)

        XCTAssertEqual(titles, ["Hush — Ready", "Open Hush", "Settings…", "Quit Hush"])

        let quitItem = menu.items.first { $0.title == "Quit Hush" }
        XCTAssertEqual(quitItem?.keyEquivalent, "q")

        state.isMainWindowOpen = false
        controller.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.first?.title, "Hush — Running in Background")
    }
}

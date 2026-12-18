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
        let suiteName = "com.hyder.HushTests.StatusBar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(userDefaults: defaults)
        let controller = StatusBarController(
            appState: state,
            onOpenMainWindow: {},
            onOpenSettings: {},
            onQuit: {}
        )

        let menu = controller.buildMenu()
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)

        XCTAssertEqual(
            titles,
            [
                "Hush — Ready",
                "Copy Last Transcript",
                "Text Cleanup",
                "Start Global Shortcut",
                "Open Hush",
                "Settings…",
                "Quit Hush"
            ]
        )

        let copyItem = menu.items.first { $0.title == "Copy Last Transcript" }
        XCTAssertEqual(copyItem?.isEnabled, false)

        let cleanupItem = menu.items.first { $0.title == "Text Cleanup" }
        XCTAssertEqual(cleanupItem?.state, .on)

        let quitItem = menu.items.first { $0.title == "Quit Hush" }
        XCTAssertEqual(quitItem?.keyEquivalent, "q")

        state.isMainWindowOpen = false
        state.lastDictation = LastDictationRecord(
            rawText: "um hello",
            finalText: "Hello.",
            didApplyCleanup: true,
            usedFallback: false,
            outcome: .pasted,
            timestamp: Date()
        )
        state.isCleanupEnabled = false
        controller.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.first?.title, "Hush — Running in Background")
        XCTAssertEqual(copyItem?.isEnabled, true)
        XCTAssertEqual(cleanupItem?.state, .off)
    }

    func testAppStateCleanupDefaultsAndPersistence() {
        let suiteName = "com.hyder.HushTests.AppLifecycle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(userDefaults: defaults)
        XCTAssertTrue(state.isCleanupEnabled)
        XCTAssertTrue(state.isContextualAIEnabled)
        XCTAssertTrue(state.removeFillerWords)
        XCTAssertEqual(state.isContextualAIAvailable, ContextualAITextProcessor.isSystemModelAvailable)
        XCTAssertEqual(state.textProcessingOptions, .contextualDefault)
        XCTAssertNotNil(state.hudController.viewModel.onStopAndPaste)
        XCTAssertNotNil(state.hudController.viewModel.onStopAndCopy)
        XCTAssertNotNil(state.hudController.viewModel.onCancel)

        state.isCleanupEnabled = false
        state.isContextualAIEnabled = false
        state.removeFillerWords = false
        XCTAssertFalse(state.textProcessingOptions.isEnabled)
        XCTAssertFalse(state.textProcessingOptions.useContextualAI)
        XCTAssertFalse(state.textProcessingOptions.removeFillers)

        let reloaded = AppState(userDefaults: defaults)
        XCTAssertFalse(reloaded.isCleanupEnabled)
        XCTAssertFalse(reloaded.isContextualAIEnabled)
        XCTAssertFalse(reloaded.removeFillerWords)
    }

    func testAppStateToggleDictationWiresToCoordinator() {
        let suiteName = "com.hyder.HushTests.AppLifecycleToggle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(userDefaults: defaults)
        defer { state.dictationCoordinator.cancelForQuit() }

        state.toggleDictation()
        switch state.dictationCoordinator.state {
        case .idle, .arming, .listening:
            break
        case .processing, .inserting, .notice:
            XCTFail("Unexpected coordinator state after toggleDictation: \(state.dictationCoordinator.state)")
        }
    }

    func testNavigationSectionTitlesAndOrder() {
        XCTAssertEqual(
            NavigationSection.allCases,
            [.overview, .history, .diagnostics, .settings]
        )
        XCTAssertEqual(NavigationSection.overview.title, "Home")
        XCTAssertEqual(NavigationSection.history.title, "Recent")
        XCTAssertEqual(NavigationSection.diagnostics.title, "Test Mic")
        XCTAssertEqual(NavigationSection.settings.title, "Settings")
    }

    func testSoundEffectsAndSelectedInputDevicePersistenceAndSync() {
        let suiteName = "com.hyder.HushTests.AudioPrefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(userDefaults: defaults)
        XCTAssertTrue(state.isSoundEffectsEnabled)
        XCTAssertNil(state.selectedInputDeviceUID)
        XCTAssertNil(state.audioCaptureService.selectedInputDeviceUID)

        state.isSoundEffectsEnabled = false
        state.selectedInputDeviceUID = "BuiltInMicrophoneDevice"
        XCTAssertEqual(state.audioCaptureService.selectedInputDeviceUID, "BuiltInMicrophoneDevice")

        let reloaded = AppState(userDefaults: defaults)
        XCTAssertFalse(reloaded.isSoundEffectsEnabled)
        XCTAssertEqual(reloaded.selectedInputDeviceUID, "BuiltInMicrophoneDevice")
        XCTAssertEqual(reloaded.audioCaptureService.selectedInputDeviceUID, "BuiltInMicrophoneDevice")

        reloaded.selectedInputDeviceUID = nil
        XCTAssertNil(reloaded.audioCaptureService.selectedInputDeviceUID)
        let cleared = AppState(userDefaults: defaults)
        XCTAssertNil(cleared.selectedInputDeviceUID)
        XCTAssertNil(cleared.audioCaptureService.selectedInputDeviceUID)
    }

    func testRecentDictationsCappedNewestFirstAndCleared() {
        let suiteName = "com.hyder.HushTests.Recent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(userDefaults: defaults)
        XCTAssertTrue(state.recentDictations.isEmpty)

        for index in 1...55 {
            let record = LastDictationRecord(
                rawText: "raw \(index)",
                finalText: "Final \(index).",
                didApplyCleanup: true,
                usedFallback: false,
                outcome: .pasted,
                timestamp: Date(timeIntervalSince1970: TimeInterval(index))
            )
            state.recordCompleted(record)
        }

        XCTAssertEqual(state.recentDictations.count, 50)
        XCTAssertEqual(state.recentDictations.first?.finalText, "Final 55.")
        XCTAssertEqual(state.recentDictations.last?.finalText, "Final 6.")
        XCTAssertEqual(state.lastDictation?.finalText, "Final 55.")

        state.clearRecentDictations()
        XCTAssertTrue(state.recentDictations.isEmpty)
    }
}

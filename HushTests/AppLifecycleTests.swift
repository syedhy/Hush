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
        let state = makeIsolatedAppState()

        XCTAssertEqual(state.selectedSection, .overview)
        XCTAssertTrue(state.isMainWindowOpen)
        XCTAssertEqual(state.status, .ready)
        XCTAssertFalse(state.isTerminating)
    }

    func testBackgroundStatusWhenMainWindowCloses() {
        let state = makeIsolatedAppState()
        state.isMainWindowOpen = false

        XCTAssertEqual(state.status, .backgroundActive)
        XCTAssertEqual(state.status.label, "Running in Background")
    }

    func testResourceRegistrationAndReverseTeardown() {
        let state = makeIsolatedAppState()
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

        let state = AppState(
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )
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
        XCTAssertNil(menu.items.first { $0.title == "Quick Rewrite" })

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

        let state = AppState(
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )
        XCTAssertTrue(state.isCleanupEnabled)
        XCTAssertTrue(state.isContextualAIEnabled)
        XCTAssertTrue(state.removeFillerWords)
        XCTAssertTrue(state.voiceCommandsEnabled)
        XCTAssertTrue(state.keepRunningInMenuBar)
        XCTAssertFalse(state.autoPauseMedia)
        XCTAssertEqual(state.isContextualAIAvailable, ContextualAITextProcessor.isSystemModelAvailable)
        var expectedDefaults = TextProcessingOptions.contextualDefault
        expectedDefaults.voiceCommandsEnabled = true
        expectedDefaults.vocabularyEntries = state.vocabularyEntries
        XCTAssertEqual(state.textProcessingOptions, expectedDefaults)
        XCTAssertNotNil(state.hudController.viewModel.onStopAndPaste)
        XCTAssertNotNil(state.hudController.viewModel.onStopAndCopy)
        XCTAssertNotNil(state.hudController.viewModel.onCancel)

        state.isCleanupEnabled = false
        state.isContextualAIEnabled = false
        state.removeFillerWords = false
        state.voiceCommandsEnabled = false
        state.keepRunningInMenuBar = false
        state.autoPauseMedia = true
        XCTAssertFalse(state.textProcessingOptions.isEnabled)
        XCTAssertFalse(state.textProcessingOptions.useContextualAI)
        XCTAssertFalse(state.textProcessingOptions.removeFillers)
        XCTAssertFalse(state.textProcessingOptions.voiceCommandsEnabled)
        XCTAssertTrue(state.mediaPlaybackService.isEnabled)

        let reloaded = AppState(
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )
        XCTAssertFalse(reloaded.isCleanupEnabled)
        XCTAssertFalse(reloaded.isContextualAIEnabled)
        XCTAssertFalse(reloaded.removeFillerWords)
        XCTAssertFalse(reloaded.voiceCommandsEnabled)
        XCTAssertFalse(reloaded.keepRunningInMenuBar)
        XCTAssertTrue(reloaded.autoPauseMedia)
    }

    func testAppStateToggleDictationWiresToCoordinator() {
        let suiteName = "com.hyder.HushTests.AppLifecycleToggle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let emptyModelsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HushEmptyModels-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: emptyModelsDir)
        }
        let modelManager = ModelManager(modelsRootDirectory: emptyModelsDir, userDefaults: defaults)

        let state = AppState(
            modelManager: modelManager,
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )
        defer { state.dictationCoordinator.cancelForQuit() }

        XCTAssertEqual(state.hudController.viewModel.phase, .hidden)
        state.toggleDictation()

        // With an empty models dir (and/or unauthorized mic in CI), coordinator must actively
        // surface a warning notice on the HUD — never silently remain hidden/no-op.
        guard case let .notice(title, _, style, _) = state.hudController.viewModel.phase else {
            return XCTFail("Expected warning notice after toggleDictation(), got \(state.hudController.viewModel.phase)")
        }
        XCTAssertEqual(style, .warning)
        XCTAssertTrue(
            title == "Microphone Access Needed" || title == "Speech Model Required",
            "Unexpected notice title: \(title)"
        )
    }

    func testNavigationSectionTitlesAndOrder() {
        XCTAssertEqual(
            NavigationSection.allCases,
            [.overview, .history, .diagnostics, .settings]
        )
        XCTAssertEqual(NavigationSection.overview.title, "Home")
        XCTAssertEqual(NavigationSection.history.title, "Recent")
        XCTAssertEqual(NavigationSection.diagnostics.title, "Audio & Models")
        XCTAssertEqual(NavigationSection.diagnostics.systemImage, "waveform")
        XCTAssertEqual(NavigationSection.settings.title, "Settings")
    }

    func testSoundEffectsAndSelectedInputDevicePersistenceAndSync() {
        let suiteName = "com.hyder.HushTests.AudioPrefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )
        XCTAssertTrue(state.isSoundEffectsEnabled)
        XCTAssertNil(state.selectedInputDeviceUID)
        XCTAssertNil(state.audioCaptureService.selectedInputDeviceUID)

        state.isSoundEffectsEnabled = false
        state.selectedInputDeviceUID = "BuiltInMicrophoneDevice"
        XCTAssertEqual(state.audioCaptureService.selectedInputDeviceUID, "BuiltInMicrophoneDevice")

        let reloaded = AppState(
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )
        XCTAssertFalse(reloaded.isSoundEffectsEnabled)
        XCTAssertEqual(reloaded.selectedInputDeviceUID, "BuiltInMicrophoneDevice")
        XCTAssertEqual(reloaded.audioCaptureService.selectedInputDeviceUID, "BuiltInMicrophoneDevice")

        reloaded.selectedInputDeviceUID = nil
        XCTAssertNil(reloaded.audioCaptureService.selectedInputDeviceUID)
        let cleared = AppState(
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )
        XCTAssertNil(cleared.selectedInputDeviceUID)
        XCTAssertNil(cleared.audioCaptureService.selectedInputDeviceUID)
    }

    private func makeIsolatedHistoryStore() -> HistoryStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HushAppLifecycleTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return HistoryStore(fileURL: dir.appendingPathComponent("history.json", isDirectory: false))
    }

    private func makeIsolatedVocabularyStore() -> VocabularyStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HushAppLifecycleVocab-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return VocabularyStore(fileURL: dir.appendingPathComponent("vocabulary.json", isDirectory: false))
    }

    private func makeIsolatedAppState() -> AppState {
        let suiteName = "com.hyder.HushTests.AppLifecycle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return AppState(
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )
    }

    func testRecentDictationsCappedNewestFirstAndCleared() {
        let suiteName = "com.hyder.HushTests.Recent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )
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

    func testVocabularyCRUDAndHistoryPreservation() async {
        let suiteName = "com.hyder.HushTests.VocabHistory.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HushVocabHistoryTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let vocabStore = VocabularyStore(fileURL: dir.appendingPathComponent("vocabulary.json"))
        let historyStore = HistoryStore(fileURL: dir.appendingPathComponent("history.json"))

        let state = AppState(
            historyStore: historyStore,
            vocabularyStore: vocabStore,
            userDefaults: defaults
        )

        state.addVocabularyEntry(spoken: "ex code", replacement: "Xcode", kind: .spelling)
        XCTAssertEqual(state.vocabularyEntries.count, 1)
        let entryID = state.vocabularyEntries[0].id
        state.toggleVocabularyEntry(id: entryID)
        XCTAssertFalse(state.vocabularyEntries[0].isEnabled)
        state.toggleVocabularyEntry(id: entryID)
        XCTAssertTrue(state.vocabularyEntries[0].isEnabled)

        state.recordCompleted(LastDictationRecord(
            rawText: "first item and second item",
            finalText: "First item and second item.",
            didApplyCleanup: true,
            usedFallback: false,
            outcome: .pasted,
            timestamp: Date()
        ))
        XCTAssertEqual(state.weeklyStats.wordsDictated, 5)
        XCTAssertEqual(state.weeklyStats.dictationCount, 1)
        // Original history entry must stay preserved!
        XCTAssertEqual(state.lastDictation?.finalText, "First item and second item.")
        XCTAssertEqual(state.recentDictations.count, 1)

        state.deleteVocabularyEntry(id: entryID)
        XCTAssertTrue(state.vocabularyEntries.isEmpty)
    }

    func testApplicationShouldTerminateKeepsRunningWhenEnabled() {
        let keepRunningKey = "hush.lifecycle.keepRunningInMenuBar"
        let hadOriginalValue = UserDefaults.standard.object(forKey: keepRunningKey) != nil
        let originalValue = UserDefaults.standard.bool(forKey: keepRunningKey)
        defer {
            if hadOriginalValue {
                UserDefaults.standard.set(originalValue, forKey: keepRunningKey)
            } else {
                UserDefaults.standard.removeObject(forKey: keepRunningKey)
            }
        }

        let delegate = AppDelegate()
        delegate.appState.keepRunningInMenuBar = true

        let reply = delegate.applicationShouldTerminate(NSApplication.shared)
        XCTAssertEqual(reply, .terminateCancel)
        XCTAssertFalse(delegate.appState.isMainWindowOpen)
    }

    func testAppStateCopyTextCallsPermanentCopy() {
        @MainActor
        final class PermanentCopySpy: TextInserting {
            var permanentlyCopied: [String] = []
            func captureTargetApp() -> TargetAppSnapshot? { nil }
            func insert(_ text: String, expectedTarget: TargetAppSnapshot?) async -> TextInsertionOutcome { .pasted }
            func canTypeLiveAtCursor(expectedTarget: TargetAppSnapshot?) async -> Bool { false }
            func applyIncrementalDelta(eraseCount: Int, insertText: String, expectedTarget: TargetAppSnapshot?) async -> Bool { false }
            func eraseTypedCharacters(count: Int, expectedTarget: TargetAppSnapshot?) async {}
            func copyTextPermanently(_ text: String) -> Bool {
                permanentlyCopied.append(text)
                return true
            }
            func stopAndCleanUp() {}
        }

        let suiteName = "com.hyder.HushTests.PermanentCopy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let spy = PermanentCopySpy()
        let state = AppState(
            textInsertionService: spy,
            historyStore: makeIsolatedHistoryStore(),
            vocabularyStore: makeIsolatedVocabularyStore(),
            userDefaults: defaults
        )

        XCTAssertTrue(state.copyTextToClipboard("Copied forever"))
        XCTAssertEqual(spy.permanentlyCopied, ["Copied forever"])
    }
}

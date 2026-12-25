import Carbon.HIToolbox
import Foundation
import XCTest
@testable import Hush

// MARK: - Test Doubles

@MainActor
private final class MockCoordinatorHotkeyService: HotkeyControlling {
    var state: HotkeyServiceState = .active(mode: .activeFilter, isPressed: false)
    var trigger: HotkeyTrigger = .optionSpace
    var triggerMode: HotkeyTriggerMode = .toggle
    var isDictationActive: Bool = false {
        didSet {
            dictationActiveHistory.append(isDictationActive)
        }
    }
    var activeTargetPID: pid_t? = nil {
        didSet {
            activeTargetPIDHistory.append(activeTargetPID)
        }
    }
    var onManualKeyboardEdit: (@MainActor () -> Void)?

    let events: AsyncStream<HotkeyEvent>
    private let continuation: AsyncStream<HotkeyEvent>.Continuation
    private(set) var dictationActiveHistory: [Bool] = []
    private(set) var activeTargetPIDHistory: [pid_t?] = []
    private(set) var stopCount = 0

    init() {
        var captured: AsyncStream<HotkeyEvent>.Continuation?
        self.events = AsyncStream { continuation in
            captured = continuation
        }
        self.continuation = captured!
    }

    deinit {
        continuation.finish()
    }

    func emit(_ event: HotkeyEvent) {
        continuation.yield(event)
    }

    func startIfAuthorized(allowListenOnlyFallback: Bool) {}
    func refreshPermissionsAndTap() {}

    func stopAndCleanUp() {
        stopCount += 1
        isDictationActive = false
        state = .stopped
    }
}

@MainActor
private final class MockCoordinatorAudioCapture: AudioCapturing {
    var state: AudioCaptureState = .idle
    var recordingDuration: TimeInterval = 0
    var currentRMS: Float = 0
    var currentPeak: Float = 0
    var hasReceivedAudioFrames: Bool = false

    var startError: Error?
    var stopResult: Result<FinalizedAudio, Error> = .success(
        FinalizedAudio(
            samples: [Float](repeating: 0.1, count: 16_000),
            sampleRate: 16_000,
            channelCount: 1,
            duration: 1.0,
            rms: 0.1
        )
    )
    var framesReadyOnStart: Bool = true

    var startCallCount = 0
    var startAsyncCallCount = 0
    var stopCallCount = 0
    var stopAsyncCallCount = 0
    var cancelCallCount = 0
    var liveSamples: [Float] = []

    func startRecording() throws {
        startCallCount += 1
        if let startError {
            state = .failed(startError as? AudioCaptureError ?? .interrupted(startError.localizedDescription))
            throw startError
        }
        if framesReadyOnStart {
            hasReceivedAudioFrames = true
            state = .recording
            recordingDuration = 0.4
            currentRMS = 0.08
            currentPeak = 0.2
        } else {
            hasReceivedAudioFrames = false
            state = .arming
        }
    }

    func startRecordingAsync() async throws {
        startAsyncCallCount += 1
        try startRecording()
    }

    func simulateFirstAudioFrame(duration: TimeInterval = 0.5, rms: Float = 0.08) {
        hasReceivedAudioFrames = true
        state = .recording
        recordingDuration = duration
        currentRMS = rms
    }

    func stopRecording() throws -> FinalizedAudio {
        stopCallCount += 1
        hasReceivedAudioFrames = false
        state = .idle
        return try stopResult.get()
    }

    func stopRecordingAsync() async throws -> FinalizedAudio {
        stopAsyncCallCount += 1
        return try stopRecording()
    }

    func cancelRecording() {
        cancelCallCount += 1
        hasReceivedAudioFrames = false
        recordingDuration = 0
        currentRMS = 0
        currentPeak = 0
        liveSamples = []
        state = .idle
    }

    func snapshotSamples() -> [Float] {
        liveSamples
    }

    func stopAndCleanUp() {
        cancelRecording()
    }
}

private actor MockCoordinatorSpeechEngine: SpeechEngine {
    nonisolated let modelInfo = SpeechModelInfo(
        id: "mock-parakeet",
        displayName: "Mock Parakeet",
        version: "1.0.0",
        license: "MIT",
        languagesSummary: "English",
        approximateSizeBytes: 1_024
    )

    private(set) var state: SpeechEngineState = .ready(
        SpeechModelInfo(
            id: "mock-parakeet",
            displayName: "Mock Parakeet",
            version: "1.0.0",
            license: "MIT",
            languagesSummary: "English",
            approximateSizeBytes: 1_024
        )
    )

    private(set) var loadCallCount = 0
    private(set) var transcribeCallCount = 0
    private(set) var transcribeRequests: [TranscriptionRequest] = []
    private(set) var partialTranscribeCallCount = 0
    private(set) var partialRequests: [TranscriptionRequest] = []
    var partialResultsQueue: [TranscriptionResult] = []
    var nextPartialResult: TranscriptionResult?
    var nextTranscriptionResult = TranscriptionResult(
        text: "um hello world",
        audioDuration: 1.0,
        inferenceDuration: 0.02,
        rtfx: 50,
        vadTrimmedDuration: 0.8,
        speechDetected: true
    )
    var transcribeError: Error?
    private var transcriptionGate: CheckedContinuation<Void, Error>?
    var shouldSuspendTranscribe = false

    func setInitialState(_ newState: SpeechEngineState) {
        state = newState
    }

    func setNextResult(_ result: TranscriptionResult) {
        nextTranscriptionResult = result
    }

    func setShouldSuspendTranscribe(_ suspend: Bool) {
        shouldSuspendTranscribe = suspend
    }

    func resumeSuspendedTranscription() {
        transcriptionGate?.resume()
        transcriptionGate = nil
    }

    func setPartialResultsQueue(_ results: [TranscriptionResult]) {
        partialResultsQueue = results
    }

    func setNextPartialResult(_ result: TranscriptionResult?) {
        nextPartialResult = result
    }

    func loadModels(asrDirectory: URL, vadModelDirectory: URL) async throws {
        loadCallCount += 1
        state = .ready(modelInfo)
    }

    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResult {
        transcribeCallCount += 1
        transcribeRequests.append(request)
        guard case .ready = state else {
            throw SpeechEngineError.notLoaded
        }
        state = .transcribing
        defer {
            if case .transcribing = state {
                state = .ready(modelInfo)
            }
        }

        if shouldSuspendTranscribe {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    transcriptionGate = continuation
                }
            } onCancel: {
                Task { await self.cancelGate() }
            }
        }

        try Task.checkCancellation()
        if let transcribeError {
            throw transcribeError
        }
        return nextTranscriptionResult
    }

    func transcribePartial(_ request: TranscriptionRequest) async throws -> TranscriptionResult {
        partialTranscribeCallCount += 1
        partialRequests.append(request)
        guard case .ready = state else {
            return TranscriptionResult(
                text: "",
                audioDuration: 0,
                inferenceDuration: 0,
                rtfx: 0,
                vadTrimmedDuration: 0,
                speechDetected: false
            )
        }
        if !partialResultsQueue.isEmpty {
            return partialResultsQueue.removeFirst()
        }
        return nextPartialResult ?? TranscriptionResult(
            text: "",
            audioDuration: 0,
            inferenceDuration: 0,
            rtfx: 0,
            vadTrimmedDuration: 0,
            speechDetected: false
        )
    }

    func unload() async {
        transcriptionGate?.resume(throwing: CancellationError())
        transcriptionGate = nil
        state = .unloaded
    }

    private func cancelGate() {
        transcriptionGate?.resume(throwing: CancellationError())
        transcriptionGate = nil
    }
}

private struct ThrowingTextProcessor: TextProcessingEngine {
    func process(_ rawText: String, options: TextProcessingOptions) throws -> TextProcessingResult {
        throw TextProcessingError.processingFailed("Simulated cleanup failure")
    }
}

private actor AsyncContextualSpyTextProcessor: TextProcessingEngine {
    private(set) var receivedOptions: [TextProcessingOptions] = []
    private let responder: @Sendable (String, TextProcessingOptions) -> TextProcessingResult

    init(
        responder: @escaping @Sendable (String, TextProcessingOptions) -> TextProcessingResult
    ) {
        self.responder = responder
    }

    nonisolated func process(_ rawText: String, options: TextProcessingOptions) throws -> TextProcessingResult {
        try DeterministicTextProcessor().process(rawText, options: options)
    }

    func processAsync(_ rawText: String, options: TextProcessingOptions) async -> TextProcessingResult {
        receivedOptions.append(options)
        return responder(rawText, options)
    }
}

@MainActor
private final class MockCoordinatorTextInserter: TextInserting {
    var capturedTarget = TargetAppSnapshot(
        processIdentifier: 4242,
        bundleIdentifier: "com.apple.TextEdit",
        localizedName: "TextEdit"
    )
    var nextOutcome: TextInsertionOutcome = .pasted
    var liveTypingEnabled: Bool = false
    var applyIncrementalDeltaResult: Bool = true
    var simulatedCursorText: String = ""
    var verifySpanResult: Bool? = true
    var permanentCopyResult: Bool = false
    private(set) var verifySpanCallCount = 0
    private(set) var permanentCopiedTexts: [String] = []
    private(set) var canTypeLiveCallCount = 0
    private(set) var appliedDeltas: [(eraseCount: Int, insertText: String, expectedTarget: TargetAppSnapshot?)] = []
    private(set) var erasedCounts: [(count: Int, expectedTarget: TargetAppSnapshot?)] = []
    private(set) var insertedTexts: [(text: String, expectedTarget: TargetAppSnapshot?)] = []
    private(set) var insertedPersistFlags: [Bool] = []
    private(set) var actionOrder: [String] = []
    private(set) var stopCount = 0

    func captureTargetApp() -> TargetAppSnapshot? {
        capturedTarget
    }

    func insert(_ text: String, expectedTarget: TargetAppSnapshot?) async -> TextInsertionOutcome {
        await insert(text, expectedTarget: expectedTarget, persistClipboard: false)
    }

    func insert(_ text: String, expectedTarget: TargetAppSnapshot?, persistClipboard: Bool) async -> TextInsertionOutcome {
        actionOrder.append("insert")
        insertedTexts.append((text, expectedTarget))
        insertedPersistFlags.append(persistClipboard)
        return nextOutcome
    }

    func canTypeLiveAtCursor(expectedTarget: TargetAppSnapshot?) async -> Bool {
        canTypeLiveCallCount += 1
        return liveTypingEnabled
    }

    func applyIncrementalDelta(
        eraseCount: Int,
        insertText: String,
        expectedTarget: TargetAppSnapshot?
    ) async -> Bool {
        actionOrder.append("delta")
        appliedDeltas.append((eraseCount, insertText, expectedTarget))
        guard applyIncrementalDeltaResult else {
            return false
        }
        if eraseCount > 0 {
            let removeCount = min(eraseCount, simulatedCursorText.count)
            simulatedCursorText.removeLast(removeCount)
        }
        simulatedCursorText.append(insertText)
        return true
    }

    func eraseTypedCharacters(count: Int, expectedTarget: TargetAppSnapshot?) async {
        actionOrder.append("erase")
        erasedCounts.append((count, expectedTarget))
        let removeCount = min(count, simulatedCursorText.count)
        simulatedCursorText.removeLast(removeCount)
    }

    func copyTextPermanently(_ text: String) -> Bool {
        actionOrder.append("copyPermanent")
        permanentCopiedTexts.append(text)
        return permanentCopyResult
    }

    func verifyCommittedSpanIntact(_ expectedText: String, expectedTarget: TargetAppSnapshot?) async -> Bool? {
        verifySpanCallCount += 1
        return verifySpanResult
    }

    func stopAndCleanUp() {
        stopCount += 1
    }
}

@MainActor
private final class MockCoordinatorPermissions: PermissionProviding {
    var isMicrophoneAuthorized: Bool = true
    var isAccessibilityTrusted: Bool = true
    var hasInputMonitoringAccess: Bool = true

    func refreshAllStatuses() {}
}

@MainActor
private final class MockCoordinatorModelManager: ModelAvailabilityProviding {
    var state: ModelManagerState
    var checkLocalAvailabilityResult: Bool

    init(
        isReady: Bool = true,
        asrURL: URL = URL(fileURLWithPath: "/tmp/asr"),
        vadURL: URL = URL(fileURLWithPath: "/tmp/vad")
    ) {
        self.state = isReady ? .ready(asrDirectory: asrURL, vadModelDirectory: vadURL) : .idle
        self.checkLocalAvailabilityResult = isReady
    }

    func checkLocalAvailability() -> Bool {
        checkLocalAvailabilityResult
    }
}

@MainActor
private final class MockCoordinatorHUD: HUDControlling {
    let viewModel = HUDViewModel()
    private(set) var events: [HUDPhase] = []
    private(set) var hideCount = 0
    private(set) var lastNoticeAutoHideAfter: TimeInterval?

    func showArming() {
        viewModel.phase = .arming
        events.append(.arming)
    }

    func updateListening(elapsed: TimeInterval, level: Float) {
        let phase = HUDPhase.listening(elapsedSeconds: elapsed, audioLevel: level)
        viewModel.phase = phase
        events.append(phase)
    }

    func showProcessing() {
        viewModel.phase = .processing
        events.append(.processing)
    }

    func showSuccess(_ message: String) {
        let phase = HUDPhase.success(message: message)
        viewModel.phase = phase
        events.append(phase)
    }

    func showNotice(
        title: String,
        detail: String?,
        style: HUDNoticeStyle,
        recoverableText: String?,
        autoHideAfter: TimeInterval?
    ) {
        lastNoticeAutoHideAfter = autoHideAfter
        let phase = HUDPhase.notice(
            title: title,
            detail: detail,
            style: style,
            recoverableText: recoverableText
        )
        viewModel.phase = phase
        events.append(phase)
    }

    func hideImmediately() {
        hideCount += 1
        viewModel.phase = .hidden
        events.append(.hidden)
    }

    func stopAndCleanUp() {
        hideImmediately()
    }
}

@MainActor
private final class MockCoordinatorSoundFeedback: SoundFeedbackProviding {
    private(set) var startedCount = 0
    private(set) var finishedCount = 0
    private(set) var copiedCount = 0
    private(set) var events: [String] = []

    func playListeningStarted() {
        startedCount += 1
        events.append("started")
    }

    func playFinished() {
        finishedCount += 1
        events.append("finished")
    }

    func playCopied() {
        copiedCount += 1
        events.append("copied")
    }
}

// MARK: - Tests

@MainActor
final class DictationCoordinatorTests: XCTestCase {
    private func makeHarness(
        triggerMode: HotkeyTriggerMode = .toggle,
        textProcessor: any TextProcessingEngine = DeterministicTextProcessor(),
        cleanupOptions: TextProcessingOptions = .default,
        liveStreamingInterval: Duration = .milliseconds(450),
        soundEffectsEnabled: Bool = true
    ) -> (
        coordinator: DictationCoordinator,
        hotkey: MockCoordinatorHotkeyService,
        audio: MockCoordinatorAudioCapture,
        speech: MockCoordinatorSpeechEngine,
        inserter: MockCoordinatorTextInserter,
        permissions: MockCoordinatorPermissions,
        models: MockCoordinatorModelManager,
        hud: MockCoordinatorHUD,
        sound: MockCoordinatorSoundFeedback,
        copiedTexts: Box<[String]>,
        completedRecords: Box<[LastDictationRecord]>
    ) {
        let hotkey = MockCoordinatorHotkeyService()
        hotkey.triggerMode = triggerMode
        let audio = MockCoordinatorAudioCapture()
        let speech = MockCoordinatorSpeechEngine()
        let inserter = MockCoordinatorTextInserter()
        let permissions = MockCoordinatorPermissions()
        let models = MockCoordinatorModelManager()
        let hud = MockCoordinatorHUD()
        let sound = MockCoordinatorSoundFeedback()
        let copiedTexts = Box<[String]>([])
        let completedRecords = Box<[LastDictationRecord]>([])

        let coordinator = DictationCoordinator(
            hotkeyService: hotkey,
            audioCaptureService: audio,
            speechEngine: speech,
            textProcessingEngine: textProcessor,
            textInsertionService: inserter,
            permissionsService: permissions,
            modelManager: models,
            hudController: hud,
            soundFeedback: sound,
            isSoundEffectsEnabled: { soundEffectsEnabled },
            liveStreamingInterval: liveStreamingInterval,
            textProcessingOptions: { cleanupOptions },
            onRecordCompleted: { record in
                completedRecords.value.append(record)
            },
            onCopyRecoveryText: { text in
                copiedTexts.value.append(text)
            }
        )
        coordinator.start()
        return (coordinator, hotkey, audio, speech, inserter, permissions, models, hud, sound, copiedTexts, completedRecords)
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline {
                return false
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    func testFullWorkflowWithCleanupEnabled() async {
        let h = makeHarness(triggerMode: .hold, cleanupOptions: .default)
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "um this is a test",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.hotkey.emit(.pressed(trigger: .optionSpace, receivedAt: .now))
        let becameListening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(becameListening)
        XCTAssertTrue(h.hotkey.isDictationActive)

        h.hotkey.emit(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.audio.startAsyncCallCount, 1)
        XCTAssertEqual(h.audio.stopAsyncCallCount, 1)
        XCTAssertEqual(h.inserter.insertedTexts.count, 1)
        XCTAssertEqual(h.inserter.insertedTexts.first?.text, "This is a test.")
        XCTAssertEqual(h.inserter.insertedTexts.first?.expectedTarget, h.inserter.capturedTarget)

        let record = try? XCTUnwrap(h.completedRecords.value.first)
        XCTAssertEqual(record?.rawText, "um this is a test")
        XCTAssertEqual(record?.finalText, "This is a test.")
        XCTAssertEqual(record?.didApplyCleanup, true)
        XCTAssertEqual(record?.usedFallback, false)
        XCTAssertEqual(record?.outcome, .pasted)

        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done!"))
        XCTAssertFalse(h.hotkey.isDictationActive)
    }

    func testToggleModeIgnoresReleaseAndSecondPressRunsProcessAsyncAndPastes() async {
        let spyProcessor = AsyncContextualSpyTextProcessor { rawText, _ in
            TextProcessingResult(
                rawText: rawText,
                processedText: "I watched Naruto yesterday.",
                didApplyCleanup: true,
                usedFallback: false,
                removedFillerCount: 1,
                didApplyContextualAI: true
            )
        }
        let h = makeHarness(
            triggerMode: .toggle,
            textProcessor: spyProcessor,
            cleanupOptions: .contextualDefault
        )
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "um i watched naroo toe yesterday",
                audioDuration: 1.2,
                inferenceDuration: 0.02,
                rtfx: 60,
                vadTrimmedDuration: 1.0,
                speechDetected: true
            )
        )

        // First press starts hands-free listening.
        h.hotkey.emit(.pressed(trigger: .optionSpace, receivedAt: .now))
        let becameListening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(becameListening)
        XCTAssertTrue(h.hotkey.isDictationActive)

        // Releasing ⌥Space in toggle mode is ignored.
        h.hotkey.emit(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))
        try? await Task.sleep(for: .milliseconds(40))
        if case .listening = h.coordinator.state {
            // Expected
        } else {
            XCTFail("Expected coordinator to stay listening after release in toggle mode, got \(h.coordinator.state)")
        }
        XCTAssertEqual(h.audio.stopAsyncCallCount, 0)
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)

        // Second press stops capture, runs async AI cleanup, and pastes.
        h.hotkey.emit(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.audio.stopAsyncCallCount, 1)
        XCTAssertEqual(h.inserter.insertedTexts.count, 1)
        XCTAssertEqual(h.inserter.insertedTexts.first?.text, "I watched Naruto yesterday.")

        let receivedOptions = await spyProcessor.receivedOptions
        XCTAssertEqual(receivedOptions.count, 1)
        XCTAssertEqual(receivedOptions.first?.useContextualAI, true)
        XCTAssertEqual(receivedOptions.first?.targetAppName, "TextEdit")

        let record = try? XCTUnwrap(h.completedRecords.value.first)
        XCTAssertEqual(record?.didApplyContextualAI, true)
        XCTAssertEqual(record?.outcome, .pasted)
        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done!"))
        XCTAssertFalse(h.hotkey.isDictationActive)
    }

    func testDuplicateHotkeyPressDuringProcessingIsIgnoredCleanly() async {
        let h = makeHarness(triggerMode: .toggle)
        await h.speech.setShouldSuspendTranscribe(true)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let becameListening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(becameListening)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let reachedProcessing = await waitUntil { h.coordinator.state == .processing }
        XCTAssertTrue(reachedProcessing)

        // Duplicate press while processing should do nothing.
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        XCTAssertEqual(h.coordinator.state, .processing)
        XCTAssertEqual(h.audio.startAsyncCallCount, 1)

        await h.speech.resumeSuspendedTranscription()
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(h.inserter.insertedTexts.count, 1)
    }

    func testFullWorkflowWithCleanupDisabledPreservesRawText() async {
        let h = makeHarness(triggerMode: .hold, cleanupOptions: .raw)
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "um raw text here",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let finished = await waitUntil { !h.completedRecords.value.isEmpty }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.inserter.insertedTexts.first?.text, "um raw text here")
        XCTAssertEqual(h.completedRecords.value.first?.didApplyCleanup, false)
        XCTAssertEqual(h.completedRecords.value.first?.usedFallback, false)
        XCTAssertEqual(h.coordinator.state, .idle)
    }

    func testCleanupFailureFallsBackToRawText() async {
        let h = makeHarness(triggerMode: .hold, textProcessor: ThrowingTextProcessor(), cleanupOptions: .default)
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "keep raw text safe",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let finished = await waitUntil { !h.completedRecords.value.isEmpty }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.inserter.insertedTexts.first?.text, "keep raw text safe")
        XCTAssertEqual(h.completedRecords.value.first?.rawText, "keep raw text safe")
        XCTAssertEqual(h.completedRecords.value.first?.finalText, "keep raw text safe")
        XCTAssertEqual(h.completedRecords.value.first?.usedFallback, true)
    }

    func testShortTapShowsHoldNoticeAndReturnsIdleWithoutTranscription() async {
        let h = makeHarness(triggerMode: .hold)
        h.audio.stopResult = .failure(AudioCaptureError.tooShort(duration: 0.12))

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let returnedIdle = await waitUntil {
            h.coordinator.state == .idle && h.audio.stopAsyncCallCount == 1
        }
        XCTAssertTrue(returnedIdle)

        let transcribeCalls = await h.speech.transcribeCallCount
        XCTAssertEqual(transcribeCalls, 0)
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(
            h.hud.viewModel.phase,
            .notice(
                title: "Hold ⌥ Space while speaking",
                detail: "Keep holding the shortcut until you finish speaking.",
                style: .info,
                recoverableText: nil
            )
        )
        XCTAssertEqual(h.hud.lastNoticeAutoHideAfter, 2.0)
        XCTAssertFalse(h.hotkey.isDictationActive)
    }

    func testShortSampleCountShowsHoldNoticeAndReturnsIdleWithoutTranscription() async {
        let h = makeHarness(triggerMode: .hold)
        h.audio.stopResult = .success(
            FinalizedAudio(
                samples: [Float](repeating: 0.1, count: AudioCaptureService.minimumSampleCount - 1),
                sampleRate: 16_000,
                channelCount: 1,
                duration: 0.2,
                rms: 0.1
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let returnedIdle = await waitUntil {
            h.coordinator.state == .idle && h.audio.stopAsyncCallCount == 1
        }
        XCTAssertTrue(returnedIdle)

        let transcribeCalls = await h.speech.transcribeCallCount
        XCTAssertEqual(transcribeCalls, 0)
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(
            h.hud.viewModel.phase,
            .notice(
                title: "Hold ⌥ Space while speaking",
                detail: "Keep holding the shortcut until you finish speaking.",
                style: .info,
                recoverableText: nil
            )
        )
        XCTAssertEqual(h.hud.lastNoticeAutoHideAfter, 2.0)
        XCTAssertFalse(h.hotkey.isDictationActive)
    }

    func testNoSpeechSilentAudioShowsNoticeWithoutInserting() async {
        let h = makeHarness(triggerMode: .hold)
        h.audio.stopResult = .failure(AudioCaptureError.emptyOrSilent)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let returnedIdle = await waitUntil {
            h.coordinator.state == .idle && h.audio.stopAsyncCallCount == 1
        }
        XCTAssertTrue(returnedIdle)

        let transcribeCalls = await h.speech.transcribeCallCount
        XCTAssertEqual(transcribeCalls, 0)
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(
            h.hud.viewModel.phase,
            .notice(title: "No speech detected", detail: nil, style: .info, recoverableText: nil)
        )
    }

    func testNoSpeechVADRejectedShowsNoticeWithoutInserting() async {
        let h = makeHarness(triggerMode: .hold)
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "",
                audioDuration: 1.0,
                inferenceDuration: 0.01,
                rtfx: 100,
                vadTrimmedDuration: 0,
                speechDetected: false
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let noticed = await waitUntil {
            if case .notice(title: "No speech detected", _, _, _) = h.hud.viewModel.phase {
                return true
            }
            return false
        }
        XCTAssertTrue(noticed)
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(h.coordinator.state, .idle)
    }

    func testEscapeWhileListeningWithValidAudioCopiesToClipboardWithoutPasting() async {
        let h = makeHarness(triggerMode: .toggle, cleanupOptions: .default)
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "um copy this without pasting",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 0.8,
                speechDetected: true
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let becameListening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(becameListening)

        h.coordinator.handleHotkeyEvent(.cancelledByEscape(receivedAt: .now))

        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.audio.stopAsyncCallCount, 1)
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(h.copiedTexts.value, ["Copy this without pasting."])
        XCTAssertEqual(
            h.hud.viewModel.phase,
            .notice(
                title: "Copied to clipboard",
                detail: "Press ⌘V to paste.",
                style: .info,
                recoverableText: "Copy this without pasting."
            )
        )
        XCTAssertEqual(h.completedRecords.value.first?.outcome, .copiedToClipboard(.pasteEventFailed))
        XCTAssertFalse(h.hotkey.isDictationActive)
    }

    func testEscapeWhileArmingOrShortRecordingCancelsCleanlyWithoutCopying() async {
        // Case 1: Esc while arming
        let hArming = makeHarness(triggerMode: .toggle)
        hArming.audio.framesReadyOnStart = false

        hArming.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        XCTAssertEqual(hArming.coordinator.state, .arming)
        XCTAssertEqual(hArming.hud.viewModel.phase, .arming)

        hArming.coordinator.handleHotkeyEvent(.cancelledByEscape(receivedAt: .now))

        XCTAssertEqual(hArming.audio.cancelCallCount, 1)
        XCTAssertEqual(hArming.audio.stopAsyncCallCount, 0)
        let armingTranscribes = await hArming.speech.transcribeCallCount
        XCTAssertEqual(armingTranscribes, 0)
        XCTAssertTrue(hArming.copiedTexts.value.isEmpty)
        XCTAssertTrue(hArming.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(hArming.hud.viewModel.phase, .hidden)
        XCTAssertEqual(hArming.coordinator.state, .idle)
        XCTAssertFalse(hArming.hotkey.isDictationActive)

        // Case 2: Esc while listening < 0.3s
        let hShort = makeHarness(triggerMode: .toggle)
        hShort.audio.framesReadyOnStart = false
        hShort.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let startedArming = await waitUntil { hShort.audio.startAsyncCallCount == 1 }
        XCTAssertTrue(startedArming)
        hShort.audio.simulateFirstAudioFrame(duration: 0.15)
        let becameListening = await waitUntil {
            if case .listening = hShort.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(becameListening)

        hShort.coordinator.handleHotkeyEvent(.cancelledByEscape(receivedAt: .now))
        XCTAssertEqual(hShort.audio.cancelCallCount, 1)
        XCTAssertEqual(hShort.audio.stopAsyncCallCount, 0)
        let shortTranscribes = await hShort.speech.transcribeCallCount
        XCTAssertEqual(shortTranscribes, 0)
        XCTAssertTrue(hShort.copiedTexts.value.isEmpty)
        XCTAssertTrue(hShort.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(hShort.hud.viewModel.phase, .hidden)
        XCTAssertEqual(hShort.coordinator.state, .idle)
        XCTAssertFalse(hShort.hotkey.isDictationActive)
    }

    func testHUDCancelButtonDiscardsAudioEvenWhenListening() async {
        let h = makeHarness(triggerMode: .toggle)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let becameListening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(becameListening)

        h.hud.viewModel.onCancel?()

        XCTAssertEqual(h.audio.cancelCallCount, 1)
        XCTAssertEqual(h.audio.stopAsyncCallCount, 0)
        let transcribeCalls = await h.speech.transcribeCallCount
        XCTAssertEqual(transcribeCalls, 0)
        XCTAssertTrue(h.copiedTexts.value.isEmpty)
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(h.hud.viewModel.phase, .hidden)
        XCTAssertEqual(h.coordinator.state, .idle)
        XCTAssertFalse(h.hotkey.isDictationActive)
    }

    func testToggleDictationAndHUDStopCallbacksFromUI() async {
        let h = makeHarness(triggerMode: .toggle)
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "hello from ui button",
                audioDuration: 0.9,
                inferenceDuration: 0.02,
                rtfx: 45,
                vadTrimmedDuration: 0.8,
                speechDetected: true
            )
        )

        // Start via toggleDictation(), stop & paste via toggleDictation().
        h.coordinator.toggleDictation()
        let becameListening1 = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(becameListening1)

        h.coordinator.toggleDictation()
        let pastedFinished = await waitUntil {
            h.completedRecords.value.count == 1 && h.coordinator.state == .idle
        }
        XCTAssertTrue(pastedFinished)
        XCTAssertEqual(h.inserter.insertedTexts.first?.text, "Hello from ui button.")

        // Start via toggleDictation(), stop & copy via HUD onStopAndCopy.
        h.coordinator.toggleDictation()
        let becameListening2 = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(becameListening2)

        h.hud.viewModel.onStopAndCopy?()
        let copyFinished = await waitUntil {
            h.completedRecords.value.count == 2 && h.coordinator.state == .idle
        }
        XCTAssertTrue(copyFinished)
        XCTAssertEqual(h.inserter.insertedTexts.count, 1)
        XCTAssertEqual(h.inserter.insertedPersistFlags, [true])
        // Only the copy-only stop calls onCopyRecoveryText; paste already wrote persistently without clearing again.
        XCTAssertEqual(h.copiedTexts.value, ["Hello from ui button."])
        XCTAssertEqual(
            h.hud.viewModel.phase,
            .notice(
                title: "Copied to clipboard",
                detail: "Press ⌘V to paste.",
                style: .info,
                recoverableText: "Hello from ui button."
            )
        )
    }

    func testEscapeCancelDuringInFlightASRIgnoresCompletionAndNeverInserts() async {
        let h = makeHarness(triggerMode: .hold)
        await h.speech.setShouldSuspendTranscribe(true)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let reachedProcessing = await waitUntil {
            h.coordinator.state == .processing
        }
        XCTAssertTrue(reachedProcessing)
        XCTAssertTrue(h.hotkey.isDictationActive)

        let generationBeforeCancel = h.coordinator.sessionGeneration
        h.coordinator.handleHotkeyEvent(.cancelledByEscape(receivedAt: .now))

        XCTAssertGreaterThan(h.coordinator.sessionGeneration, generationBeforeCancel)
        XCTAssertEqual(h.coordinator.state, .idle)
        XCTAssertEqual(h.hud.viewModel.phase, .hidden)
        XCTAssertFalse(h.hotkey.isDictationActive)

        await h.speech.resumeSuspendedTranscription()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertTrue(h.copiedTexts.value.isEmpty)
        XCTAssertTrue(h.completedRecords.value.isEmpty)
    }

    func testAccessibilityDeniedShowsCopyNoticeAndRetainsRecord() async {
        let h = makeHarness(triggerMode: .hold, cleanupOptions: .default)
        h.inserter.nextOutcome = .copiedToClipboard(.accessibilityDenied)
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "hello fallback",
                audioDuration: 1.0,
                inferenceDuration: 0.01,
                rtfx: 100,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let finished = await waitUntil { !h.completedRecords.value.isEmpty }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done! Copied"))
        XCTAssertEqual(h.completedRecords.value.first?.outcome, .copiedToClipboard(.accessibilityDenied))
        XCTAssertEqual(h.coordinator.state, .idle)
    }

    func testInsertionFailureRetainsTranscriptAndRecoveryCopyCallbackWorks() async {
        let h = makeHarness(triggerMode: .hold, cleanupOptions: .default)
        h.inserter.nextOutcome = .failed(.securePasswordField)
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "retain this transcript",
                audioDuration: 1.0,
                inferenceDuration: 0.01,
                rtfx: 100,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let finished = await waitUntil { !h.completedRecords.value.isEmpty }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done! Copied"))
        XCTAssertEqual(h.completedRecords.value.first?.finalText, "Retain this transcript.")
        XCTAssertEqual(h.copiedTexts.value, ["Retain this transcript."])
    }

    func testMissingMicrophoneAndMissingModelShowNoticesAndStayIdle() {
        let h = makeHarness()
        h.permissions.isMicrophoneAuthorized = false

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        XCTAssertEqual(h.audio.startAsyncCallCount, 0)
        XCTAssertEqual(h.coordinator.state, .idle)
        if case let .notice(title, _, style, _) = h.hud.viewModel.phase {
            XCTAssertEqual(title, "Microphone Access Needed")
            XCTAssertEqual(style, .warning)
        } else {
            XCTFail("Expected microphone permission notice")
        }

        h.permissions.isMicrophoneAuthorized = true
        h.models.state = .idle
        h.models.checkLocalAvailabilityResult = false

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        XCTAssertEqual(h.audio.startAsyncCallCount, 0)
        XCTAssertEqual(h.coordinator.state, .idle)
        if case let .notice(title, _, style, _) = h.hud.viewModel.phase {
            XCTAssertEqual(title, "Speech Model Required")
            XCTAssertEqual(style, .warning)
        } else {
            XCTFail("Expected model required notice")
        }
    }

    func testVerifiedModelsAutoLoadWhenEngineIsUnloaded() async {
        let h = makeHarness(triggerMode: .hold)
        await h.speech.setInitialState(.unloaded)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let finished = await waitUntil { !h.completedRecords.value.isEmpty }
        XCTAssertTrue(finished)

        let loadCalls = await h.speech.loadCallCount
        XCTAssertEqual(loadCalls, 1)
        XCTAssertEqual(h.inserter.insertedTexts.count, 1)
    }

    func testCancelForQuitStopsRecordingAndProcessingSafely() async {
        let h = makeHarness(triggerMode: .hold)
        await h.speech.setShouldSuspendTranscribe(true)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))

        let reachedProcessing = await waitUntil { h.coordinator.state == .processing }
        XCTAssertTrue(reachedProcessing)

        h.coordinator.cancelForQuit()

        XCTAssertEqual(h.coordinator.state, .idle)
        XCTAssertEqual(h.hud.viewModel.phase, .hidden)
        XCTAssertFalse(h.hotkey.isDictationActive)
        XCTAssertGreaterThanOrEqual(h.audio.cancelCallCount, 1)

        await h.speech.resumeSuspendedTranscription()
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
    }

    // MARK: - Live Streaming Dictation & Esc Erase-and-Copy

    func testLiveStreamingDeltasTypeAndRevisePrefixWithoutPrematurePeriod() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(25)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "um hello ther",
                audioDuration: 0.4,
                inferenceDuration: 0.01,
                rtfx: 40,
                vadTrimmedDuration: 0.4,
                speechDetected: true
            ),
            TranscriptionResult(
                text: "um hello there worm",
                audioDuration: 0.6,
                inferenceDuration: 0.01,
                rtfx: 40,
                vadTrimmedDuration: 0.6,
                speechDetected: true
            ),
            TranscriptionResult(
                text: "um hello there world",
                audioDuration: 0.8,
                inferenceDuration: 0.01,
                rtfx: 40,
                vadTrimmedDuration: 0.8,
                speechDetected: true
            )
        ])
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "um hello there world",
                audioDuration: 0.9,
                inferenceDuration: 0.02,
                rtfx: 45,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let firstPartialApplied = await waitUntil { h.inserter.appliedDeltas.count == 1 }
        XCTAssertTrue(firstPartialApplied)
        XCTAssertEqual(h.inserter.simulatedCursorText, "Hello ther")
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "Hello ther")

        // Growth < 3,200 samples must NOT trigger another partial decode.
        h.audio.liveSamples = [Float](repeating: 0.1, count: 6_000)
        try? await Task.sleep(for: .milliseconds(60))
        let partialCountAfterSmallGrowth = await h.speech.partialTranscribeCallCount
        XCTAssertEqual(partialCountAfterSmallGrowth, 1)

        // Growth >= 3,200 samples triggers second partial decode.
        h.audio.liveSamples = [Float](repeating: 0.1, count: 8_000)
        let secondPartialApplied = await waitUntil { h.inserter.appliedDeltas.count == 2 }
        XCTAssertTrue(secondPartialApplied)
        XCTAssertEqual(h.inserter.appliedDeltas[1].eraseCount, 0)
        XCTAssertEqual(h.inserter.appliedDeltas[1].insertText, "e worm")
        XCTAssertEqual(h.inserter.simulatedCursorText, "Hello there worm")

        // Third partial revises "worm" -> "world" via common prefix "Hello there wor".
        h.audio.liveSamples = [Float](repeating: 0.1, count: 11_200)
        let thirdPartialApplied = await waitUntil { h.inserter.appliedDeltas.count == 3 }
        XCTAssertTrue(thirdPartialApplied)
        XCTAssertEqual(h.inserter.appliedDeltas[2].eraseCount, 1)
        XCTAssertEqual(h.inserter.appliedDeltas[2].insertText, "ld")
        XCTAssertEqual(h.inserter.simulatedCursorText, "Hello there world")
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "Hello there world")

        // Final press appends trailing period via delta instead of full insert.
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(h.inserter.simulatedCursorText, "Hello there world.")
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "")
        XCTAssertEqual(h.completedRecords.value.first?.outcome, .pasted)
    }

    func testFinalStopAppliesContextualAICorrectionDiffAndFallsBackToInsertWhenEmptyDeltaFails() async {
        let spyProcessor = AsyncContextualSpyTextProcessor { rawText, _ in
            TextProcessingResult(
                rawText: rawText,
                processedText: "I watched Naruto yesterday.",
                didApplyCleanup: true,
                usedFallback: false,
                removedFillerCount: 1,
                didApplyContextualAI: true
            )
        }
        let h = makeHarness(
            triggerMode: .toggle,
            textProcessor: spyProcessor,
            cleanupOptions: .contextualDefault,
            liveStreamingInterval: .milliseconds(25)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "um i watched naroo toe",
                audioDuration: 0.5,
                inferenceDuration: 0.01,
                rtfx: 50,
                vadTrimmedDuration: 0.5,
                speechDetected: true
            )
        ])
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "um i watched naroo toe yesterday",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 1.0,
                speechDetected: true
            )
        )

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let partialCommitted = await waitUntil { h.inserter.simulatedCursorText == "I watched naroo toe" }
        XCTAssertTrue(partialCommitted)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.inserter.appliedDeltas.count, 2)
        XCTAssertEqual(h.inserter.appliedDeltas[1].eraseCount, 9) // "naroo toe"
        XCTAssertEqual(h.inserter.appliedDeltas[1].insertText, "Naruto yesterday.")
        XCTAssertEqual(h.inserter.simulatedCursorText, "I watched Naruto yesterday.")
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)

        // When committedCursorText is empty and applyIncrementalDelta returns false, fall back to insert().
        let hFallback = makeHarness(
            triggerMode: .hold,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(500)
        )
        hFallback.inserter.liveTypingEnabled = true
        hFallback.inserter.applyIncrementalDeltaResult = false
        await hFallback.speech.setNextResult(
            TranscriptionResult(
                text: "quick fallback test",
                audioDuration: 0.5,
                inferenceDuration: 0.01,
                rtfx: 50,
                vadTrimmedDuration: 0.5,
                speechDetected: true
            )
        )

        hFallback.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listeningFallback = await waitUntil {
            if case .listening = hFallback.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listeningFallback)
        hFallback.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))
        let fallbackFinished = await waitUntil {
            !hFallback.completedRecords.value.isEmpty && hFallback.coordinator.state == .idle
        }
        XCTAssertTrue(fallbackFinished)
        XCTAssertEqual(hFallback.inserter.insertedTexts.first?.text, "Quick fallback test.")
    }

    func testEscapeErasesLiveTypedCharactersAndCopiesFinalTranscriptToClipboard() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(25)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "hello worl",
                audioDuration: 0.5,
                inferenceDuration: 0.01,
                rtfx: 50,
                vadTrimmedDuration: 0.5,
                speechDetected: true
            )
        ])
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "hello world",
                audioDuration: 0.9,
                inferenceDuration: 0.02,
                rtfx: 45,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let typed = await waitUntil { h.inserter.simulatedCursorText == "Hello worl" }
        XCTAssertTrue(typed)

        h.coordinator.handleHotkeyEvent(.cancelledByEscape(receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.inserter.erasedCounts.count, 1)
        XCTAssertEqual(h.inserter.erasedCounts.first?.count, 10)
        XCTAssertEqual(h.inserter.erasedCounts.first?.expectedTarget, h.inserter.capturedTarget)
        XCTAssertEqual(h.inserter.simulatedCursorText, "")
        XCTAssertEqual(h.copiedTexts.value, ["Hello world."])
        XCTAssertEqual(
            h.hud.viewModel.phase,
            .notice(
                title: "Erased & copied to clipboard",
                detail: "Press ⌘V to paste.",
                style: .info,
                recoverableText: "Hello world."
            )
        )
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "")
        XCTAssertEqual(h.completedRecords.value.first?.outcome, .copiedToClipboard(.pasteEventFailed))

        // Fallback: if final decode returns empty after partial typed text, Esc still erases & copies typedSoFar.
        let hEmptyFinal = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(25)
        )
        hEmptyFinal.inserter.liveTypingEnabled = true
        await hEmptyFinal.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "partial words",
                audioDuration: 0.5,
                inferenceDuration: 0.01,
                rtfx: 50,
                vadTrimmedDuration: 0.5,
                speechDetected: true
            )
        ])
        await hEmptyFinal.speech.setNextResult(
            TranscriptionResult(
                text: "",
                audioDuration: 0.8,
                inferenceDuration: 0.01,
                rtfx: 50,
                vadTrimmedDuration: 0,
                speechDetected: false
            )
        )

        hEmptyFinal.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        hEmptyFinal.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let typedFallback = await waitUntil { hEmptyFinal.inserter.simulatedCursorText == "Partial words" }
        XCTAssertTrue(typedFallback)

        hEmptyFinal.coordinator.handleHotkeyEvent(.cancelledByEscape(receivedAt: .now))
        let fallbackDone = await waitUntil {
            !hEmptyFinal.completedRecords.value.isEmpty && hEmptyFinal.coordinator.state == .idle
        }
        XCTAssertTrue(fallbackDone)
        XCTAssertEqual(hEmptyFinal.inserter.erasedCounts.first?.count, 13)
        XCTAssertEqual(hEmptyFinal.inserter.simulatedCursorText, "")
        XCTAssertEqual(hEmptyFinal.copiedTexts.value, ["Partial words"])
        if case let .notice(title, _, _, recoverableText) = hEmptyFinal.hud.viewModel.phase {
            XCTAssertEqual(title, "Erased & copied to clipboard")
            XCTAssertEqual(recoverableText, "Partial words")
        } else {
            XCTFail("Expected Erased & copied to clipboard notice")
        }
    }

    func testNonAXFallbackUpdatesLivePreviewOnlyAndInsertsAtEnd() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(25)
        )
        h.inserter.liveTypingEnabled = false
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "live preview only",
                audioDuration: 0.5,
                inferenceDuration: 0.01,
                rtfx: 50,
                vadTrimmedDuration: 0.5,
                speechDetected: true
            )
        ])
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "live preview only works",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 1.0,
                speechDetected: true
            )
        )

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let previewUpdated = await waitUntil {
            h.hud.viewModel.liveTranscriptPreview == "Live preview only"
        }
        XCTAssertTrue(previewUpdated)
        XCTAssertTrue(h.inserter.appliedDeltas.isEmpty)
        XCTAssertEqual(h.inserter.simulatedCursorText, "")

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        XCTAssertTrue(h.inserter.appliedDeltas.isEmpty)
        XCTAssertEqual(h.inserter.insertedTexts.count, 1)
        XCTAssertEqual(h.inserter.insertedTexts.first?.text, "Live preview only works.")
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "")
    }

    func testCancelClearsLiveTranscriptPreviewAndCommittedCursorText() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(25)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "stalled draft",
                audioDuration: 0.5,
                inferenceDuration: 0.01,
                rtfx: 50,
                vadTrimmedDuration: 0.5,
                speechDetected: true
            )
        ])

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let previewPopulated = await waitUntil {
            h.hud.viewModel.liveTranscriptPreview == "Stalled draft" &&
            h.inserter.simulatedCursorText == "Stalled draft"
        }
        XCTAssertTrue(previewPopulated)

        h.coordinator.cancelActiveDictation()
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "")
        XCTAssertEqual(h.coordinator.state, .idle)

        // Starting a new session must not think "Stalled draft" is still committed.
        h.inserter.simulatedCursorText = ""
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "fresh start",
                audioDuration: 0.5,
                inferenceDuration: 0.01,
                rtfx: 50,
                vadTrimmedDuration: 0.5,
                speechDetected: true
            )
        ])
        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let secondSessionTyped = await waitUntil {
            h.inserter.appliedDeltas.count == 2
        }
        XCTAssertTrue(secondSessionTyped)
        XCTAssertEqual(h.inserter.appliedDeltas[1].eraseCount, 0)
        XCTAssertEqual(h.inserter.appliedDeltas[1].insertText, "Fresh start")

        h.coordinator.stopAndCleanUp()
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "")
    }

    // MARK: - Instant Finish & Sound Effects

    func testInstantFinishSkipsFullASRAndContextualAIWhenShortTailAfterLiveStreaming() async {
        let spyProcessor = AsyncContextualSpyTextProcessor { rawText, _ in
            TextProcessingResult(
                rawText: rawText,
                processedText: "Should not run AI.",
                didApplyCleanup: true,
                usedFallback: false,
                removedFillerCount: 0,
                didApplyContextualAI: true
            )
        }
        let h = makeHarness(
            triggerMode: .toggle,
            textProcessor: spyProcessor,
            cleanupOptions: .contextualDefault,
            liveStreamingInterval: .milliseconds(25)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "um hello world",
                audioDuration: 0.75,
                inferenceDuration: 0.01,
                rtfx: 75,
                vadTrimmedDuration: 0.75,
                speechDetected: true
            )
        ])

        h.audio.liveSamples = [Float](repeating: 0.1, count: 12_000)
        // Final audio has 16,000 samples => 4,000 tail samples (< 5,600 / 0.35s).
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))

        let typed = await waitUntil { h.inserter.simulatedCursorText == "Hello world" }
        XCTAssertTrue(typed)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        let transcribeCalls = await h.speech.transcribeCallCount
        XCTAssertEqual(transcribeCalls, 0)
        let asyncOptions = await spyProcessor.receivedOptions
        XCTAssertTrue(asyncOptions.isEmpty)

        XCTAssertEqual(h.inserter.simulatedCursorText, "Hello world.")
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertFalse(h.hud.events.contains(.processing))
        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done!"))
        XCTAssertEqual(h.copiedTexts.value, ["Hello world."])
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "")

        XCTAssertEqual(h.sound.startedCount, 1)
        XCTAssertEqual(h.sound.finishedCount, 1)
        XCTAssertEqual(h.sound.copiedCount, 0)

        let record = try? XCTUnwrap(h.completedRecords.value.first)
        XCTAssertEqual(record?.rawText, "um hello world")
        XCTAssertEqual(record?.finalText, "Hello world.")
        XCTAssertEqual(record?.didApplyCleanup, true)
        XCTAssertEqual(record?.didApplyContextualAI, false)
        XCTAssertEqual(record?.outcome, .pasted)
    }

    func testInstantFinishTriggersWhenTailSamplesAreSilentBelowRMSThreshold() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(25)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "silent tail test",
                audioDuration: 0.3,
                inferenceDuration: 0.01,
                rtfx: 30,
                vadTrimmedDuration: 0.3,
                speechDetected: true
            )
        ])

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        let silentTail = [Float](repeating: 0.0005, count: 11_200) // 0.7s >= 0.35s, RMS = 0.0005 < 0.002
        h.audio.stopResult = .success(
            FinalizedAudio(
                samples: h.audio.liveSamples + silentTail,
                sampleRate: 16_000,
                channelCount: 1,
                duration: 1.0,
                rms: 0.055
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let typed = await waitUntil { h.inserter.simulatedCursorText == "Silent tail test" }
        XCTAssertTrue(typed)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        let transcribeCalls = await h.speech.transcribeCallCount
        XCTAssertEqual(transcribeCalls, 0)
        XCTAssertEqual(h.inserter.simulatedCursorText, "Silent tail test.")
        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done!"))
        XCTAssertEqual(h.copiedTexts.value, ["Silent tail test."])
        XCTAssertEqual(h.sound.finishedCount, 1)
    }

    func testFullASRAndAIRunWhenUntranscribedSpeechTailExists() async {
        let spyProcessor = AsyncContextualSpyTextProcessor { rawText, _ in
            TextProcessingResult(
                rawText: rawText,
                processedText: "Hello everyone here.",
                didApplyCleanup: true,
                usedFallback: false,
                removedFillerCount: 0,
                didApplyContextualAI: true
            )
        }
        let h = makeHarness(
            triggerMode: .toggle,
            textProcessor: spyProcessor,
            cleanupOptions: .contextualDefault,
            liveStreamingInterval: .milliseconds(25)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "hello",
                audioDuration: 0.3,
                inferenceDuration: 0.01,
                rtfx: 30,
                vadTrimmedDuration: 0.3,
                speechDetected: true
            )
        ])
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "hello everyone here",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 1.0,
                speechDetected: true
            )
        )

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        // Final audio has 16,000 samples of 0.1 => 11,200 tail samples (>= 5,600) with RMS 0.1 (>= 0.002).
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let typed = await waitUntil { h.inserter.simulatedCursorText == "Hello" }
        XCTAssertTrue(typed)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        let transcribeCalls = await h.speech.transcribeCallCount
        XCTAssertEqual(transcribeCalls, 1)
        let asyncOptions = await spyProcessor.receivedOptions
        XCTAssertEqual(asyncOptions.count, 1)
        XCTAssertEqual(asyncOptions.first?.useContextualAI, true)
        XCTAssertEqual(h.inserter.simulatedCursorText, "Hello everyone here.")
        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done!"))
        XCTAssertEqual(h.sound.startedCount, 1)
        XCTAssertEqual(h.sound.finishedCount, 1)
    }

    func testSoundFeedbackFiresOnceOnLiveFramesAndRespectsDisabledSetting() async {
        // Case 1: Delayed live frames + Esc copy-only
        let h = makeHarness(triggerMode: .toggle, soundEffectsEnabled: true)
        h.audio.framesReadyOnStart = false
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "copied chime check",
                audioDuration: 1.0,
                inferenceDuration: 0.01,
                rtfx: 100,
                vadTrimmedDuration: 1.0,
                speechDetected: true
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let startedArming = await waitUntil { h.audio.startAsyncCallCount == 1 }
        XCTAssertTrue(startedArming)
        XCTAssertEqual(h.sound.startedCount, 0)

        h.audio.simulateFirstAudioFrame(duration: 0.5, rms: 0.08)
        let becameListening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(becameListening)

        // Wait through multiple meter poll ticks to ensure start chime fires only once.
        try? await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(h.sound.startedCount, 1)

        h.coordinator.handleHotkeyEvent(.cancelledByEscape(receivedAt: .now))
        let copyFinished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(copyFinished)
        XCTAssertEqual(h.sound.events, ["started", "copied"])
        XCTAssertEqual(h.sound.finishedCount, 0)

        // Case 2: Sound effects disabled
        let hMuted = makeHarness(triggerMode: .hold, soundEffectsEnabled: false)
        hMuted.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let mutedListening = await waitUntil {
            if case .listening = hMuted.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(mutedListening)
        hMuted.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))
        let mutedDone = await waitUntil {
            !hMuted.completedRecords.value.isEmpty && hMuted.coordinator.state == .idle
        }
        XCTAssertTrue(mutedDone)
        XCTAssertTrue(hMuted.sound.events.isEmpty)
    }

    func testMediaPauseResumeAndLockedTargetClearedOnExit() async {
        @MainActor
        final class MockMedia: MediaPlaybackControlling {
            var isEnabled: Bool = true
            var pausedApps: Set<MediaPlaybackApp> = []
            var pauseCount = 0
            var resumeCount = 0
            func pauseIfPlaying() async { pauseCount += 1 }
            func resumeIfPaused() async { resumeCount += 1 }
        }

        @MainActor
        final class TrackingInserter: TextInserting {
            var captureElementCount = 0
            var clearCount = 0
            var simulatedCursorText = ""
            func captureTargetApp() -> TargetAppSnapshot? {
                captureElementCount += 1
                return TargetAppSnapshot(processIdentifier: 99, bundleIdentifier: "com.apple.Notes", localizedName: "Notes")
            }
            func clearLockedTarget() {
                clearCount += 1
            }
            func insert(_ text: String, expectedTarget: TargetAppSnapshot?) async -> TextInsertionOutcome {
                simulatedCursorText += text
                return .pasted
            }
            func canTypeLiveAtCursor(expectedTarget: TargetAppSnapshot?) async -> Bool { false }
            func applyIncrementalDelta(eraseCount: Int, insertText: String, expectedTarget: TargetAppSnapshot?) async -> Bool { false }
            func eraseTypedCharacters(count: Int, expectedTarget: TargetAppSnapshot?) async {}
            func stopAndCleanUp() {}
        }

        let hotkey = MockCoordinatorHotkeyService()
        hotkey.triggerMode = .toggle
        let audio = MockCoordinatorAudioCapture()
        let speech = MockCoordinatorSpeechEngine()
        let inserter = TrackingInserter()
        let permissions = MockCoordinatorPermissions()
        let modelManager = MockCoordinatorModelManager()
        let hud = MockCoordinatorHUD()
        let media = MockMedia()
        let completed = Box<[LastDictationRecord]>([])

        let coordinator = DictationCoordinator(
            hotkeyService: hotkey,
            audioCaptureService: audio,
            speechEngine: speech,
            textProcessingEngine: DeterministicTextProcessor(),
            textInsertionService: inserter,
            permissionsService: permissions,
            modelManager: modelManager,
            hudController: hud,
            mediaPlaybackService: media,
            vocabularyEntries: { [VocabularyEntry(spoken: "ex code", replacement: "Xcode", kind: .spelling)] },
            voiceCommandsEnabled: { true },
            onRecordCompleted: { completed.value.append($0) }
        )

        await speech.setNextResult(
            TranscriptionResult(
                text: "open ex code please",
                audioDuration: 1.0,
                inferenceDuration: 0.01,
                rtfx: 100,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening = await waitUntil {
            if case .listening = coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening)
        let paused = await waitUntil { media.pauseCount == 1 }
        XCTAssertTrue(paused)
        XCTAssertEqual(inserter.captureElementCount, 1)
        XCTAssertEqual(inserter.clearCount, 0)

        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil { !completed.value.isEmpty && coordinator.state == .idle }
        XCTAssertTrue(finished)
        let resumed = await waitUntil { media.resumeCount == 1 }
        XCTAssertTrue(resumed)
        XCTAssertEqual(inserter.clearCount, 1)
        XCTAssertEqual(completed.value.first?.finalText, "Open Xcode please.")
    }

    func testLiveScratchThatErasesCommittedTextCleanly() async {
        let hotkey = MockCoordinatorHotkeyService()
        hotkey.triggerMode = .toggle
        let audio = MockCoordinatorAudioCapture()
        let speech = MockCoordinatorSpeechEngine()
        let inserter = MockCoordinatorTextInserter()
        inserter.liveTypingEnabled = true
        let permissions = MockCoordinatorPermissions()
        let modelManager = MockCoordinatorModelManager()
        let hud = MockCoordinatorHUD()

        let coordinator = DictationCoordinator(
            hotkeyService: hotkey,
            audioCaptureService: audio,
            speechEngine: speech,
            textProcessingEngine: DeterministicTextProcessor(),
            textInsertionService: inserter,
            permissionsService: permissions,
            modelManager: modelManager,
            hudController: hud,
            liveStreamingInterval: .milliseconds(20),
            voiceCommandsEnabled: { true }
        )

        await speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "oops wrong line",
                audioDuration: 0.3,
                inferenceDuration: 0.01,
                rtfx: 30,
                vadTrimmedDuration: 0.3,
                speechDetected: true
            ),
            TranscriptionResult(
                text: "oops wrong line scratch that",
                audioDuration: 0.6,
                inferenceDuration: 0.01,
                rtfx: 60,
                vadTrimmedDuration: 0.6,
                speechDetected: true
            )
        ])

        audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let typedInitial = await waitUntil { inserter.simulatedCursorText == "Oops wrong line" }
        XCTAssertTrue(typedInitial)

        audio.liveSamples = [Float](repeating: 0.1, count: 9_600)
        // "scratch that" deletes only the last word ("line"), keeping "Oops wrong".
        let scratched = await waitUntil {
            inserter.simulatedCursorText == "Oops wrong"
                && hud.viewModel.liveTranscriptPreview == "Oops wrong"
        }
        XCTAssertTrue(scratched)

        coordinator.cancelActiveDictation()
        XCTAssertEqual(coordinator.state, .idle)
    }

    // MARK: - Phase 2 Integration Tests

    func testAlwaysCopiesPermanentlyAfterPasteFinishAndOnCancel() async {
        let hotkey = MockCoordinatorHotkeyService()
        hotkey.triggerMode = .toggle
        let audio = MockCoordinatorAudioCapture()
        let speech = MockCoordinatorSpeechEngine()
        let inserter = MockCoordinatorTextInserter()
        inserter.permanentCopyResult = true
        let permissions = MockCoordinatorPermissions()
        let models = MockCoordinatorModelManager()
        let hud = MockCoordinatorHUD()
        let completed = Box<[LastDictationRecord]>([])

        let coordinator = DictationCoordinator(
            hotkeyService: hotkey,
            audioCaptureService: audio,
            speechEngine: speech,
            textProcessingEngine: DeterministicTextProcessor(),
            textInsertionService: inserter,
            permissionsService: permissions,
            modelManager: models,
            hudController: hud,
            onRecordCompleted: { completed.value.append($0) }
        )

        await speech.setNextResult(
            TranscriptionResult(
                text: "copy after paste",
                audioDuration: 1.0,
                inferenceDuration: 0.01,
                rtfx: 100,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening = await waitUntil {
            if case .listening = coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening)

        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil { completed.value.count == 1 && coordinator.state == .idle }
        XCTAssertTrue(finished)
        // Non-live-typing paste uses persistClipboard: true so it does NOT call clearContents() again right after Cmd+V.
        XCTAssertEqual(inserter.insertedPersistFlags, [true])
        XCTAssertTrue(inserter.permanentCopiedTexts.isEmpty)
        XCTAssertEqual(inserter.actionOrder, ["insert"])

        // Cancel via Esc with valid audio permanently copies.
        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening2 = await waitUntil {
            if case .listening = coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening2)
        coordinator.handleHotkeyEvent(.cancelledByEscape(receivedAt: .now))
        let finished2 = await waitUntil { completed.value.count == 2 && coordinator.state == .idle }
        XCTAssertTrue(finished2)
        XCTAssertEqual(inserter.permanentCopiedTexts, ["Copy after paste."])
    }

    func testActiveTargetPIDSetOnStartAndClearedOnExit() async {
        let h = makeHarness(triggerMode: .toggle)
        XCTAssertNil(h.hotkey.activeTargetPID)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening)
        XCTAssertEqual(h.hotkey.activeTargetPID, h.inserter.capturedTarget.processIdentifier)

        h.coordinator.cancelActiveDictation()
        XCTAssertNil(h.hotkey.activeTargetPID)
        XCTAssertEqual(h.coordinator.state, .idle)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening2 = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening2)
        XCTAssertEqual(h.hotkey.activeTargetPID, h.inserter.capturedTarget.processIdentifier)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil { !h.completedRecords.value.isEmpty && h.coordinator.state == .idle }
        XCTAssertTrue(finished)
        XCTAssertNil(h.hotkey.activeTargetPID)
    }

    func testManualKeyboardEditWithoutNewSpeechSkipsOverwriteAndHidesImmediately() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(20)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "hello world",
                audioDuration: 0.3,
                inferenceDuration: 0.01,
                rtfx: 30,
                vadTrimmedDuration: 0.3,
                speechDetected: true
            )
        ])

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.audio.stopResult = .success(
            FinalizedAudio(
                samples: [Float](repeating: 0.1, count: 4_800),
                sampleRate: 16_000,
                channelCount: 1,
                duration: 0.3,
                rms: 0.1
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let typed = await waitUntil { h.inserter.simulatedCursorText == "Hello world" }
        XCTAssertTrue(typed)

        // User hits Backspace manually.
        h.inserter.simulatedCursorText = "Hello"
        h.hotkey.onManualKeyboardEdit?()
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "")

        let deltasBeforeStop = h.inserter.appliedDeltas.count
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let returnedIdle = await waitUntil { h.coordinator.state == .idle && h.audio.stopAsyncCallCount == 1 }
        XCTAssertTrue(returnedIdle)

        let transcribeCalls = await h.speech.transcribeCallCount
        XCTAssertEqual(transcribeCalls, 0)
        XCTAssertEqual(h.inserter.appliedDeltas.count, deltasBeforeStop)
        XCTAssertTrue(h.inserter.insertedTexts.isEmpty)
        XCTAssertEqual(h.inserter.simulatedCursorText, "Hello")
        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done!"))
    }

    func testManualKeyboardEditWithNewSpeechAppendsOnlyNewAudio() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(20)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "initial draft",
                audioDuration: 0.3,
                inferenceDuration: 0.01,
                rtfx: 30,
                vadTrimmedDuration: 0.3,
                speechDetected: true
            )
        ])
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "new sentence",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.audio.stopResult = .success(
            FinalizedAudio(
                samples: [Float](repeating: 0.1, count: 20_800),
                sampleRate: 16_000,
                channelCount: 1,
                duration: 1.3,
                rms: 0.1
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let typed = await waitUntil { h.inserter.simulatedCursorText == "Initial draft" }
        XCTAssertTrue(typed)

        // User edits field manually, then continues speaking 16,000 new samples.
        h.inserter.simulatedCursorText = "Edited "
        h.hotkey.onManualKeyboardEdit?()

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil { !h.completedRecords.value.isEmpty && h.coordinator.state == .idle }
        XCTAssertTrue(finished)

        let requests = await h.speech.transcribeRequests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.samples.count, 16_000)
        XCTAssertEqual(h.inserter.appliedDeltas.last?.eraseCount, 0)
        XCTAssertEqual(h.inserter.appliedDeltas.last?.insertText, "New sentence.")
        XCTAssertEqual(h.inserter.simulatedCursorText, "Edited New sentence.")
    }

    func testVerifyCommittedSpanFalseProtectsManualEditDuringLiveTick() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(20)
        )
        h.inserter.liveTypingEnabled = true
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "first part",
                audioDuration: 0.3,
                inferenceDuration: 0.01,
                rtfx: 30,
                vadTrimmedDuration: 0.3,
                speechDetected: true
            ),
            TranscriptionResult(
                text: "first part revised",
                audioDuration: 0.6,
                inferenceDuration: 0.01,
                rtfx: 60,
                vadTrimmedDuration: 0.6,
                speechDetected: true
            )
        ])

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let typed = await waitUntil { h.inserter.simulatedCursorText == "First part" }
        XCTAssertTrue(typed)

        // Simulate external edit detected via AX span verification.
        h.inserter.verifySpanResult = false
        h.inserter.simulatedCursorText = "User changed"
        h.audio.liveSamples = [Float](repeating: 0.1, count: 9_600)

        let verified = await waitUntil { h.inserter.verifySpanCallCount >= 1 }
        XCTAssertTrue(verified)
        try? await Task.sleep(for: .milliseconds(40))

        XCTAssertEqual(h.inserter.appliedDeltas.count, 1)
        XCTAssertEqual(h.inserter.simulatedCursorText, "User changed")
        XCTAssertEqual(h.hud.viewModel.liveTranscriptPreview, "")

        h.coordinator.cancelActiveDictation()
    }

    func testScratchThatClearingCommittedTextShowsScratchedAndRecordsOriginal() async {
        var voiceCmdOptions = TextProcessingOptions.default
        voiceCmdOptions.voiceCommandsEnabled = true

        let hScratch = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: voiceCmdOptions,
            liveStreamingInterval: .milliseconds(20)
        )
        hScratch.inserter.liveTypingEnabled = true
        await hScratch.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "oops",
                audioDuration: 0.3,
                inferenceDuration: 0.01,
                rtfx: 30,
                vadTrimmedDuration: 0.3,
                speechDetected: true
            )
        ])
        await hScratch.speech.setNextResult(
            TranscriptionResult(
                text: "oops scratch that",
                audioDuration: 1.0,
                inferenceDuration: 0.01,
                rtfx: 100,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        hScratch.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        hScratch.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let typed = await waitUntil { hScratch.inserter.simulatedCursorText == "Oops" }
        XCTAssertTrue(typed)

        hScratch.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let scratched = await waitUntil { hScratch.coordinator.state == .idle && hScratch.inserter.simulatedCursorText.isEmpty }
        XCTAssertTrue(scratched)
        if case let .notice(title, _, style, _) = hScratch.hud.viewModel.phase {
            XCTAssertEqual(title, "Scratched")
            XCTAssertEqual(style, .info)
        } else {
            XCTFail("Expected Scratched notice, got \(hScratch.hud.viewModel.phase)")
        }
        XCTAssertEqual(hScratch.completedRecords.value.first?.rawText, "oops scratch that")
        XCTAssertEqual(hScratch.completedRecords.value.first?.finalText, "")
    }

    func testLiveTypingDisabledSkipsPartialStreamingAndPastesAllOnFinish() async {
        let hotkey = MockCoordinatorHotkeyService()
        hotkey.triggerMode = .toggle
        let audio = MockCoordinatorAudioCapture()
        let speech = MockCoordinatorSpeechEngine()
        let inserter = MockCoordinatorTextInserter()
        inserter.liveTypingEnabled = true
        let permissions = MockCoordinatorPermissions()
        let modelManager = MockCoordinatorModelManager()
        let hud = MockCoordinatorHUD()
        let completed = Box<[LastDictationRecord]>([])

        let coordinator = DictationCoordinator(
            hotkeyService: hotkey,
            audioCaptureService: audio,
            speechEngine: speech,
            textProcessingEngine: DeterministicTextProcessor(),
            textInsertionService: inserter,
            permissionsService: permissions,
            modelManager: modelManager,
            hudController: hud,
            liveStreamingInterval: .milliseconds(15),
            isLiveTypingEnabled: { false },
            onRecordCompleted: { completed.value.append($0) }
        )

        await speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "partial should not type",
                audioDuration: 0.3,
                inferenceDuration: 0.01,
                rtfx: 30,
                vadTrimmedDuration: 0.3,
                speechDetected: true
            )
        ])
        await speech.setNextResult(
            TranscriptionResult(
                text: "full transcript pasted at finish",
                audioDuration: 1.5,
                inferenceDuration: 0.01,
                rtfx: 150,
                vadTrimmedDuration: 1.4,
                speechDetected: true
            )
        )

        audio.liveSamples = [Float](repeating: 0.1, count: 8_000)
        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening = await waitUntil {
            if case .listening = coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening)
        try? await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(inserter.simulatedCursorText, "")
        let partialCalls = await speech.partialTranscribeCallCount
        XCTAssertEqual(partialCalls, 0)

        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil { completed.value.count == 1 && coordinator.state == .idle }
        XCTAssertTrue(finished)
        XCTAssertEqual(inserter.insertedTexts.map(\.text), ["Full transcript pasted at finish."])
        XCTAssertEqual(hud.viewModel.phase, .success(message: "Done!"))
    }

    func testStartOutsideTextBoxDisablesLiveTypingAndKeepsOriginalTarget() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(20)
        )
        // Live typing enabled in settings, but NO text box focused at dictation start.
        h.inserter.liveTypingEnabled = false
        let originalTarget = TargetAppSnapshot(
            processIdentifier: 1001,
            bundleIdentifier: "com.apple.finder",
            localizedName: "Finder"
        )
        h.inserter.capturedTarget = originalTarget
        await h.speech.setPartialResultsQueue([
            TranscriptionResult(
                text: "dictated outside box",
                audioDuration: 0.4,
                inferenceDuration: 0.01,
                rtfx: 40,
                vadTrimmedDuration: 0.4,
                speechDetected: true
            )
        ])
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "dictated outside box pasted in chatgpt",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.audio.liveSamples = [Float](repeating: 0.1, count: 4_800)
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(h.inserter.appliedDeltas.isEmpty)
        XCTAssertEqual(h.inserter.simulatedCursorText, "")

        // User switches apps before pressing shortcut to end dictation: deliverFinalPaste
        // preserves the original target captured at start rather than pasting into the new app.
        h.inserter.capturedTarget = TargetAppSnapshot(
            processIdentifier: 2002,
            bundleIdentifier: "com.openai.codex",
            localizedName: "ChatGPT"
        )
        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        XCTAssertTrue(h.inserter.appliedDeltas.isEmpty)
        XCTAssertEqual(h.inserter.insertedTexts.count, 1)
        XCTAssertEqual(h.inserter.insertedTexts.first?.text, "Dictated outside box pasted in chatgpt.")
        XCTAssertEqual(h.inserter.insertedTexts.first?.expectedTarget, originalTarget)
        XCTAssertEqual(h.inserter.insertedPersistFlags, [true])
        XCTAssertTrue(h.copiedTexts.value.isEmpty)
        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done!"))
    }

    func testStartOutsideTextBoxAndEndOutsideTextBoxCopiesToClipboard() async {
        let h = makeHarness(
            triggerMode: .toggle,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(20)
        )
        h.inserter.liveTypingEnabled = false
        h.inserter.nextOutcome = .failed(.noFocusedElement)
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "copy me instead",
                audioDuration: 1.0,
                inferenceDuration: 0.02,
                rtfx: 50,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening)

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.copiedTexts.value, ["Copy me instead."])
        XCTAssertEqual(h.hud.viewModel.phase, .success(message: "Done! Copied"))
    }

    func testLiveTypingEmptyCommittedFallbackKeepsOriginalTargetApp() async {
        let h = makeHarness(
            triggerMode: .hold,
            cleanupOptions: .default,
            liveStreamingInterval: .milliseconds(500)
        )
        h.inserter.liveTypingEnabled = true
        h.inserter.applyIncrementalDeltaResult = false
        let originalTarget = TargetAppSnapshot(
            processIdentifier: 1111,
            bundleIdentifier: "com.apple.TextEdit",
            localizedName: "TextEdit"
        )
        h.inserter.capturedTarget = originalTarget
        await h.speech.setNextResult(
            TranscriptionResult(
                text: "switched app fallback",
                audioDuration: 0.8,
                inferenceDuration: 0.01,
                rtfx: 80,
                vadTrimmedDuration: 0.7,
                speechDetected: true
            )
        )

        h.coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening = await waitUntil {
            if case .listening = h.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening)

        h.inserter.capturedTarget = TargetAppSnapshot(
            processIdentifier: 3333,
            bundleIdentifier: "com.openai.codex",
            localizedName: "ChatGPT"
        )
        h.coordinator.handleHotkeyEvent(.released(trigger: .optionSpace, reason: .normal, receivedAt: .now))
        let finished = await waitUntil {
            !h.completedRecords.value.isEmpty && h.coordinator.state == .idle
        }
        XCTAssertTrue(finished)

        XCTAssertEqual(h.inserter.insertedTexts.count, 1)
        XCTAssertEqual(h.inserter.insertedTexts.first?.expectedTarget, originalTarget)
        XCTAssertEqual(h.inserter.insertedPersistFlags, [true])
        XCTAssertTrue(h.copiedTexts.value.isEmpty)
    }

    func testFinalPasteTargetsOriginalAppWhenLiveTypingDisabledAndUserSwitchesApps() async {
        let hotkey = MockCoordinatorHotkeyService()
        hotkey.triggerMode = .toggle
        let audio = MockCoordinatorAudioCapture()
        let speech = MockCoordinatorSpeechEngine()
        let inserter = MockCoordinatorTextInserter()
        let originalTarget = TargetAppSnapshot(
            processIdentifier: 1111,
            bundleIdentifier: "com.apple.TextEdit",
            localizedName: "TextEdit"
        )
        inserter.capturedTarget = originalTarget
        inserter.liveTypingEnabled = true
        let permissions = MockCoordinatorPermissions()
        let models = MockCoordinatorModelManager()
        let hud = MockCoordinatorHUD()
        let completed = Box<[LastDictationRecord]>([])

        let coordinator = DictationCoordinator(
            hotkeyService: hotkey,
            audioCaptureService: audio,
            speechEngine: speech,
            textProcessingEngine: DeterministicTextProcessor(),
            textInsertionService: inserter,
            permissionsService: permissions,
            modelManager: models,
            hudController: hud,
            isLiveTypingEnabled: { false },
            onRecordCompleted: { completed.value.append($0) }
        )

        await speech.setNextResult(
            TranscriptionResult(
                text: "keep original target",
                audioDuration: 1.0,
                inferenceDuration: 0.01,
                rtfx: 100,
                vadTrimmedDuration: 0.9,
                speechDetected: true
            )
        )

        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let listening = await waitUntil {
            if case .listening = coordinator.state { return true }
            return false
        }
        XCTAssertTrue(listening)

        // User switches apps mid-dictation before stopping.
        inserter.capturedTarget = TargetAppSnapshot(
            processIdentifier: 9999,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari"
        )

        coordinator.handleHotkeyEvent(.pressed(trigger: .optionSpace, receivedAt: .now))
        let finished = await waitUntil { !completed.value.isEmpty && coordinator.state == .idle }
        XCTAssertTrue(finished)

        XCTAssertEqual(inserter.insertedTexts.count, 1)
        XCTAssertEqual(inserter.insertedTexts.first?.expectedTarget, originalTarget)
    }
}

private final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

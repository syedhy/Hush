import Accelerate
import AppKit
import Foundation
import Observation

/// Snapshot of a completed dictation turn retained in memory for recovery and status UI.
struct LastDictationRecord: Equatable, Sendable {
    let rawText: String
    let finalText: String
    let didApplyCleanup: Bool
    let usedFallback: Bool
    let didApplyContextualAI: Bool
    let outcome: TextInsertionOutcome
    let timestamp: Date

    init(
        rawText: String,
        finalText: String,
        didApplyCleanup: Bool,
        usedFallback: Bool,
        didApplyContextualAI: Bool = false,
        outcome: TextInsertionOutcome,
        timestamp: Date
    ) {
        self.rawText = rawText
        self.finalText = finalText
        self.didApplyCleanup = didApplyCleanup
        self.usedFallback = usedFallback
        self.didApplyContextualAI = didApplyContextualAI
        self.outcome = outcome
        self.timestamp = timestamp
    }
}

/// High-level state machine for global dictation.
enum DictationState: Equatable, Sendable {
    case idle
    case arming
    case listening(elapsedSeconds: TimeInterval)
    case processing
    case inserting
    case notice(String)
}

/// Abstraction over `AudioCaptureService` enabling deterministic coordinator unit tests.
@MainActor
protocol AudioCapturing: AnyObject, AppResource {
    var state: AudioCaptureState { get }
    var recordingDuration: TimeInterval { get }
    var currentRMS: Float { get }
    var currentPeak: Float { get }
    var hasReceivedAudioFrames: Bool { get }
    func startRecording() throws
    func startRecordingAsync() async throws
    func stopRecording() throws -> FinalizedAudio
    func stopRecordingAsync() async throws -> FinalizedAudio
    func cancelRecording()
    func snapshotSamples() -> [Float]
}

extension AudioCaptureService: AudioCapturing {}

/// Abstraction over `FloatingHUDController` enabling headless coordinator unit tests.
@MainActor
protocol HUDControlling: AnyObject, AppResource {
    var viewModel: HUDViewModel { get }
    func showArming()
    func updateListening(elapsed: TimeInterval, level: Float)
    func showProcessing()
    func showSuccess(_ message: String)
    func showNotice(
        title: String,
        detail: String?,
        style: HUDNoticeStyle,
        recoverableText: String?,
        autoHideAfter: TimeInterval?
    )
    func hideImmediately()
}

extension FloatingHUDController: HUDControlling {}

/// Abstraction over `ModelManager` availability checks for testing.
@MainActor
protocol ModelAvailabilityProviding: AnyObject {
    var state: ModelManagerState { get }
    func checkLocalAvailability() -> Bool
}

extension ModelManager: ModelAvailabilityProviding {}

/// Orchestrates global push-to-talk dictation across hotkey events, audio capture,
/// speech recognition, text cleanup, HUD feedback, and target text insertion.
@MainActor
@Observable
final class DictationCoordinator: AppResource {
    private static let hudMeterInterval: Duration = .milliseconds(33) // ~30 Hz
    private static let defaultLiveStreamingInterval: Duration = .milliseconds(450)
    private static let minimumPartialSampleCount: Int = 4_800
    private static let minimumPartialDeltaSamples: Int = 3_200
    private static let instantFinishMaxTailSamples: Int = 5_600 // < 0.35 s at 16 kHz
    private static let instantFinishMaxTailRMS: Float = 0.002

    private(set) var state: DictationState = .idle
    private(set) var sessionGeneration: UInt64 = 0
    private(set) var lastDictation: LastDictationRecord?

    @ObservationIgnored
    private let hotkeyService: any HotkeyControlling
    @ObservationIgnored
    private let audioCaptureService: any AudioCapturing
    @ObservationIgnored
    private let speechEngine: any SpeechEngine
    @ObservationIgnored
    private let textProcessingEngine: any TextProcessingEngine
    @ObservationIgnored
    private let textInsertionService: any TextInserting
    @ObservationIgnored
    private let permissionsService: any PermissionProviding
    @ObservationIgnored
    private let modelManager: any ModelAvailabilityProviding
    @ObservationIgnored
    private let hudController: any HUDControlling
    @ObservationIgnored
    private let soundFeedback: any SoundFeedbackProviding

    @ObservationIgnored
    private let liveStreamingInterval: Duration
    @ObservationIgnored
    private let isSoundEffectsEnabled: @MainActor () -> Bool
    @ObservationIgnored
    private let textProcessingOptionsProvider: @MainActor () -> TextProcessingOptions
    @ObservationIgnored
    private let onSpeechEngineStateChange: (@MainActor (SpeechEngineState) -> Void)?
    @ObservationIgnored
    private let onRecordCompleted: (@MainActor (LastDictationRecord) -> Void)?
    @ObservationIgnored
    private let onCopyRecoveryText: (@MainActor (String) -> Void)?

    @ObservationIgnored
    private var eventListenerTask: Task<Void, Never>?
    @ObservationIgnored
    private var recordingStartTask: Task<Void, Never>?
    @ObservationIgnored
    private var listeningTimerTask: Task<Void, Never>?
    @ObservationIgnored
    private var liveStreamingTask: Task<Void, Never>?
    @ObservationIgnored
    private var processingTask: Task<Void, Never>?
    @ObservationIgnored
    private var modelLoadTask: Task<Void, Error>?
    @ObservationIgnored
    private var activeTargetApp: TargetAppSnapshot?
    @ObservationIgnored
    private var isStoppingCapture: Bool = false
    @ObservationIgnored
    private var liveTypingSupported: Bool = false
    @ObservationIgnored
    private var committedCursorText: String = ""
    @ObservationIgnored
    private var lastPartialSampleCount: Int = 0
    @ObservationIgnored
    private var lastPartialRawText: String = ""
    @ObservationIgnored
    private var isPartialTranscriptionInFlight: Bool = false
    @ObservationIgnored
    private var didPlayStartSound: Bool = false

    private enum DeliveryMode {
        case pasteAtCursor
        case copyOnly
    }

    init(
        hotkeyService: any HotkeyControlling,
        audioCaptureService: any AudioCapturing,
        speechEngine: any SpeechEngine,
        textProcessingEngine: any TextProcessingEngine,
        textInsertionService: any TextInserting,
        permissionsService: any PermissionProviding,
        modelManager: any ModelAvailabilityProviding,
        hudController: any HUDControlling,
        soundFeedback: (any SoundFeedbackProviding)? = nil,
        isSoundEffectsEnabled: @escaping @MainActor () -> Bool = { true },
        liveStreamingInterval: Duration = DictationCoordinator.defaultLiveStreamingInterval,
        textProcessingOptions: @escaping @MainActor () -> TextProcessingOptions = { .default },
        onSpeechEngineStateChange: (@MainActor (SpeechEngineState) -> Void)? = nil,
        onRecordCompleted: (@MainActor (LastDictationRecord) -> Void)? = nil,
        onCopyRecoveryText: (@MainActor (String) -> Void)? = nil
    ) {
        self.hotkeyService = hotkeyService
        self.audioCaptureService = audioCaptureService
        self.speechEngine = speechEngine
        self.textProcessingEngine = textProcessingEngine
        self.textInsertionService = textInsertionService
        self.permissionsService = permissionsService
        self.modelManager = modelManager
        self.hudController = hudController
        self.soundFeedback = soundFeedback ?? SoundFeedbackService()
        self.isSoundEffectsEnabled = isSoundEffectsEnabled
        self.liveStreamingInterval = liveStreamingInterval
        self.textProcessingOptionsProvider = textProcessingOptions
        self.onSpeechEngineStateChange = onSpeechEngineStateChange
        self.onRecordCompleted = onRecordCompleted
        self.onCopyRecoveryText = onCopyRecoveryText
        wireHUDCallbacks()
    }

    deinit {
        eventListenerTask?.cancel()
        recordingStartTask?.cancel()
        listeningTimerTask?.cancel()
        liveStreamingTask?.cancel()
        processingTask?.cancel()
        modelLoadTask?.cancel()
    }

    /// Binds HUD callbacks and begins consuming global hotkey events.
    func start() {
        wireHUDCallbacks()

        guard eventListenerTask == nil else { return }
        let stream = hotkeyService.events
        eventListenerTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                self.handleHotkeyEvent(event)
            }
        }
    }

    /// Toggles dictation from the UI (starts listening when idle/notice, stops & pastes when arming/listening).
    func toggleDictation() {
        switch state {
        case .idle, .notice:
            startDictation()
        case .arming, .listening:
            stopAndPasteFromUI()
        case .processing, .inserting:
            return
        }
    }

    /// Stops active capture from the HUD/UI, processes the transcript, and pastes at the cursor.
    func stopAndPasteFromUI() {
        stopCaptureAndDeliver(mode: .pasteAtCursor)
    }

    /// Stops active capture from the HUD/UI (`Esc · Copy`), copying valid audio to the clipboard or cancelling if too short.
    func stopAndCopyFromUI() {
        handleEscape()
    }

    /// Processes a single hotkey event through the dictation state machine.
    func handleHotkeyEvent(_ event: HotkeyEvent) {
        switch event {
        case .pressed:
            handlePressed()
        case .released:
            handleReleased()
        case .cancelledByEscape:
            handleEscape()
        }
    }

    /// Cancels any active capture or in-flight transcription/processing, discards audio, and returns to `.idle`.
    func cancelActiveDictation() {
        guard state != .idle else {
            hotkeyService.isDictationActive = false
            resetLiveStreamingState()
            return
        }

        sessionGeneration &+= 1
        hotkeyService.isDictationActive = false
        isStoppingCapture = false
        recordingStartTask?.cancel()
        recordingStartTask = nil
        listeningTimerTask?.cancel()
        listeningTimerTask = nil
        liveStreamingTask?.cancel()
        liveStreamingTask = nil
        processingTask?.cancel()
        processingTask = nil
        activeTargetApp = nil
        resetLiveStreamingState()

        audioCaptureService.cancelRecording()
        hudController.hideImmediately()
        state = .idle
    }

    /// Stops all active dictation work and tears down event listeners for safe app quit (`⌘Q`).
    func cancelForQuit() {
        stopAndCleanUp()
    }

    /// `AppResource` teardown hook invoked on termination.
    func stopAndCleanUp() {
        sessionGeneration &+= 1
        hotkeyService.isDictationActive = false
        isStoppingCapture = false

        eventListenerTask?.cancel()
        eventListenerTask = nil
        recordingStartTask?.cancel()
        recordingStartTask = nil
        listeningTimerTask?.cancel()
        listeningTimerTask = nil
        liveStreamingTask?.cancel()
        liveStreamingTask = nil
        processingTask?.cancel()
        processingTask = nil
        modelLoadTask?.cancel()
        modelLoadTask = nil
        activeTargetApp = nil
        resetLiveStreamingState()

        audioCaptureService.cancelRecording()
        hudController.hideImmediately()
        state = .idle
    }

    // MARK: - Private Flow

    private func wireHUDCallbacks() {
        hudController.viewModel.onStopAndPaste = { [weak self] in
            self?.stopAndPasteFromUI()
        }
        hudController.viewModel.onStopAndCopy = { [weak self] in
            self?.stopAndCopyFromUI()
        }
        hudController.viewModel.onCancel = { [weak self] in
            self?.cancelActiveDictation()
        }
        hudController.viewModel.onCopyRecovery = { [weak self] text in
            guard let self else { return }
            self.onCopyRecoveryText?(text)
            self.hudController.showSuccess("Copied")
        }
    }

    private func handlePressed() {
        switch state {
        case .idle, .notice:
            startDictation()
        case .arming, .listening:
            stopCaptureAndDeliver(mode: .pasteAtCursor)
        case .processing, .inserting:
            return
        }
    }

    private func handleReleased() {
        guard hotkeyService.triggerMode == .hold else {
            return
        }

        switch state {
        case .arming, .listening:
            stopCaptureAndDeliver(mode: .pasteAtCursor)
        case .idle, .processing, .inserting, .notice:
            return
        }
    }

    private func handleEscape() {
        switch state {
        case .listening:
            guard !isStoppingCapture else { return }
            guard audioCaptureService.recordingDuration >= AudioCaptureService.minimumDurationSeconds
                || !committedCursorText.isEmpty else {
                cancelActiveDictation()
                return
            }
            stopCaptureAndDeliver(mode: .copyOnly)
        case .arming, .processing, .notice:
            cancelActiveDictation()
        case .idle:
            hotkeyService.isDictationActive = false
        case .inserting:
            return
        }
    }

    private func startDictation() {
        // Capture target application context first before any UI or async changes.
        let capturedTarget = textInsertionService.captureTargetApp()

        permissionsService.refreshAllStatuses()
        guard permissionsService.isMicrophoneAuthorized else {
            presentNoticeAndReturnToIdle(
                title: "Microphone Access Needed",
                detail: "Grant Microphone access in System Settings or Overview to dictate.",
                style: .warning,
                recoverableText: nil
            )
            return
        }

        guard let directories = verifiedModelDirectories() else {
            switch modelManager.state {
            case .downloading, .verifying:
                presentNoticeAndReturnToIdle(
                    title: "Speech Model Preparing",
                    detail: "Wait for the local speech model download to finish.",
                    style: .info,
                    recoverableText: nil
                )
            default:
                presentNoticeAndReturnToIdle(
                    title: "Speech Model Required",
                    detail: "Download the local speech model in Overview or Diagnostics first.",
                    style: .warning,
                    recoverableText: nil
                )
            }
            return
        }

        sessionGeneration &+= 1
        let generation = sessionGeneration
        isStoppingCapture = false
        activeTargetApp = capturedTarget
        resetLiveStreamingState()
        state = .arming
        hotkeyService.isDictationActive = true
        hudController.showArming()

        // Warm/load the speech engine asynchronously while audio capture arms so the start of speech is not clipped.
        startModelLoadIfNeeded(
            asrDirectory: directories.asr,
            vadModelDirectory: directories.vad,
            generation: generation
        )

        recordingStartTask?.cancel()
        recordingStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let liveSupportedTask = Task { @MainActor [weak self] () -> Bool in
                guard let self else { return false }
                return await self.textInsertionService.canTypeLiveAtCursor(expectedTarget: capturedTarget)
            }
            do {
                try await self.audioCaptureService.startRecordingAsync()
            } catch is CancellationError {
                liveSupportedTask.cancel()
                return
            } catch {
                liveSupportedTask.cancel()
                guard !Task.isCancelled, self.sessionGeneration == generation else { return }
                self.sessionGeneration &+= 1
                self.isStoppingCapture = false
                self.hotkeyService.isDictationActive = false
                self.activeTargetApp = nil
                self.resetLiveStreamingState()
                self.presentNoticeAndReturnToIdle(
                    title: "Microphone Unavailable",
                    detail: error.localizedDescription,
                    style: .error,
                    recoverableText: nil
                )
                return
            }

            let liveSupported = await liveSupportedTask.value

            guard !Task.isCancelled, self.sessionGeneration == generation else {
                if self.state == .idle {
                    self.audioCaptureService.cancelRecording()
                }
                return
            }

            self.liveTypingSupported = liveSupported

            if !self.isStoppingCapture {
                if self.audioCaptureService.hasReceivedAudioFrames || self.audioCaptureService.state == .recording {
                    let elapsed = self.audioCaptureService.recordingDuration
                    let level = self.normalizedLevel(fromRMS: self.audioCaptureService.currentRMS)
                    self.state = .listening(elapsedSeconds: elapsed)
                    self.hudController.updateListening(elapsed: elapsed, level: level)
                    self.playListeningStartedIfNeeded()
                }

                self.startListeningTimer(generation: generation)
                self.startLiveStreamingLoop(generation: generation, expectedTarget: capturedTarget)
            }
        }
    }

    private func stopCaptureAndDeliver(mode: DeliveryMode) {
        guard !isStoppingCapture else { return }
        switch state {
        case .arming, .listening:
            break
        case .idle, .processing, .inserting, .notice:
            return
        }

        isStoppingCapture = true
        let generation = sessionGeneration
        listeningTimerTask?.cancel()
        listeningTimerTask = nil
        let pendingLiveTask = liveStreamingTask
        pendingLiveTask?.cancel()
        liveStreamingTask = nil

        let pendingStartTask = recordingStartTask
        processingTask?.cancel()
        processingTask = Task { @MainActor [weak self] in
            await self?.stopCaptureAndRunPipeline(
                pendingStartTask: pendingStartTask,
                pendingLiveTask: pendingLiveTask,
                generation: generation,
                deliveryMode: mode
            )
        }
    }

    private func stopCaptureAndRunPipeline(
        pendingStartTask: Task<Void, Never>?,
        pendingLiveTask: Task<Void, Never>?,
        generation: UInt64,
        deliveryMode: DeliveryMode
    ) async {
        if let pendingStartTask {
            await pendingStartTask.value
        }
        if let pendingLiveTask {
            await pendingLiveTask.value
        }

        guard !Task.isCancelled, sessionGeneration == generation else {
            isStoppingCapture = false
            return
        }

        let targetApp = activeTargetApp
        activeTargetApp = nil

        let finalizedAudio: FinalizedAudio?
        var captureError: Error?
        do {
            finalizedAudio = try await audioCaptureService.stopRecordingAsync()
        } catch is CancellationError {
            isStoppingCapture = false
            return
        } catch {
            finalizedAudio = nil
            captureError = error
        }

        guard !Task.isCancelled, sessionGeneration == generation else {
            isStoppingCapture = false
            return
        }

        let typedSoFar = committedCursorText
        let lastRawSoFar = lastPartialRawText
        let partialSampleCount = lastPartialSampleCount
        committedCursorText = ""

        if deliveryMode == .copyOnly && !typedSoFar.isEmpty {
            await textInsertionService.eraseTypedCharacters(
                count: typedSoFar.count,
                expectedTarget: targetApp
            )
            guard !Task.isCancelled, sessionGeneration == generation else {
                isStoppingCapture = false
                return
            }
        }

        if let captureError {
            if deliveryMode == .copyOnly && !typedSoFar.isEmpty {
                isStoppingCapture = false
                hotkeyService.isDictationActive = false
                finishCopyOnlyFallback(typedSoFar: typedSoFar)
                return
            }
            if let audioError = captureError as? AudioCaptureError {
                handleCaptureStopError(audioError, deliveryMode: deliveryMode)
                return
            }
            sessionGeneration &+= 1
            isStoppingCapture = false
            hotkeyService.isDictationActive = false
            if deliveryMode == .copyOnly {
                resetLiveStreamingState()
                hudController.hideImmediately()
                state = .idle
            } else {
                presentNoticeAndReturnToIdle(
                    title: "Audio Capture Failed",
                    detail: captureError.localizedDescription,
                    style: .error,
                    recoverableText: nil
                )
            }
            return
        }

        guard let finalizedAudio, finalizedAudio.samples.count >= AudioCaptureService.minimumSampleCount else {
            if deliveryMode == .copyOnly && !typedSoFar.isEmpty {
                isStoppingCapture = false
                hotkeyService.isDictationActive = false
                finishCopyOnlyFallback(typedSoFar: typedSoFar)
                return
            }
            sessionGeneration &+= 1
            isStoppingCapture = false
            hotkeyService.isDictationActive = false
            if deliveryMode == .copyOnly {
                resetLiveStreamingState()
                hudController.hideImmediately()
                state = .idle
            } else {
                presentShortCaptureNotice()
            }
            return
        }

        isStoppingCapture = false

        if deliveryMode == .pasteAtCursor,
           canUseInstantFinish(
               finalizedAudio: finalizedAudio,
               typedSoFar: typedSoFar,
               lastPartialSampleCount: partialSampleCount
           ) {
            await runInstantFinishDelivery(
                typedSoFar: typedSoFar,
                lastPartialRawText: lastRawSoFar,
                expectedTarget: targetApp,
                generation: generation
            )
            return
        }

        // Keep `isDictationActive = true` through `.processing` so `Esc` can cancel in-flight ASR.
        state = .processing
        hudController.showProcessing()

        await runProcessingAndDelivery(
            audio: finalizedAudio,
            expectedTarget: targetApp,
            typedSoFar: typedSoFar,
            generation: generation,
            deliveryMode: deliveryMode
        )
    }

    private func canUseInstantFinish(
        finalizedAudio: FinalizedAudio,
        typedSoFar: String,
        lastPartialSampleCount: Int
    ) -> Bool {
        guard liveTypingSupported, !typedSoFar.isEmpty else {
            return false
        }

        let tailStartIndex = min(lastPartialSampleCount, finalizedAudio.samples.count)
        let tailSamplesCount = max(0, finalizedAudio.samples.count - tailStartIndex)
        if tailSamplesCount < Self.instantFinishMaxTailSamples {
            return true
        }

        let tailSlice = Array(finalizedAudio.samples[tailStartIndex...])
        let tailRMS = vDSP.rootMeanSquare(tailSlice)
        return tailRMS.isFinite && tailRMS < Self.instantFinishMaxTailRMS
    }

    private func runInstantFinishDelivery(
        typedSoFar: String,
        lastPartialRawText: String,
        expectedTarget: TargetAppSnapshot?,
        generation: UInt64
    ) async {
        let sourceRawOrTyped = lastPartialRawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? typedSoFar
            : lastPartialRawText

        var deterministicFinishOptions = textProcessingOptionsProvider()
        deterministicFinishOptions.isPartial = false
        deterministicFinishOptions.useContextualAI = false
        if deterministicFinishOptions.targetAppName == nil {
            deterministicFinishOptions.targetAppName = expectedTarget?.localizedName
        }

        let processed = textProcessingEngine.processWithFallback(
            sourceRawOrTyped,
            options: deterministicFinishOptions
        )

        hotkeyService.isDictationActive = false
        state = .inserting

        let outcome = await deliverFinalPaste(
            finalText: processed.processedText,
            typedSoFar: typedSoFar,
            expectedTarget: expectedTarget
        )

        guard !Task.isCancelled, sessionGeneration == generation else { return }

        let record = LastDictationRecord(
            rawText: processed.rawText,
            finalText: processed.processedText,
            didApplyCleanup: processed.didApplyCleanup,
            usedFallback: processed.usedFallback,
            didApplyContextualAI: processed.didApplyContextualAI,
            outcome: outcome,
            timestamp: Date()
        )
        lastDictation = record
        onRecordCompleted?(record)

        if case .pasted = outcome {
            playSoundIfEnabled { $0.playFinished() }
            resetLiveStreamingState()
            hudController.showSuccess("Done!")
            state = .idle
        } else {
            presentInsertionOutcome(outcome, recoverableText: processed.processedText)
        }
    }

    private func handleCaptureStopError(_ captureError: AudioCaptureError, deliveryMode: DeliveryMode) {
        sessionGeneration &+= 1
        isStoppingCapture = false
        hotkeyService.isDictationActive = false
        activeTargetApp = nil

        if deliveryMode == .copyOnly {
            switch captureError {
            case .tooShort, .emptyOrSilent:
                hudController.hideImmediately()
                state = .idle
                return
            default:
                break
            }
        }

        switch captureError {
        case .tooShort:
            presentShortCaptureNotice()
        case .emptyOrSilent:
            presentNoticeAndReturnToIdle(
                title: "No speech detected",
                detail: nil,
                style: .info,
                recoverableText: nil
            )
        case .permissionDenied:
            presentNoticeAndReturnToIdle(
                title: "Microphone Access Needed",
                detail: captureError.localizedDescription,
                style: .warning,
                recoverableText: nil
            )
        default:
            presentNoticeAndReturnToIdle(
                title: "Audio Capture Failed",
                detail: captureError.localizedDescription,
                style: .error,
                recoverableText: nil
            )
        }
    }

    private func runProcessingAndDelivery(
        audio: FinalizedAudio,
        expectedTarget: TargetAppSnapshot?,
        typedSoFar: String,
        generation: UInt64,
        deliveryMode: DeliveryMode
    ) async {
        do {
            if let loadTask = modelLoadTask {
                try await loadTask.value
            }

            try Task.checkCancellation()
            guard sessionGeneration == generation else { return }

            onSpeechEngineStateChange?(.transcribing)
            let request = TranscriptionRequest(
                samples: audio.samples,
                sampleRate: audio.sampleRate
            )
            let transcription = try await speechEngine.transcribe(request)
            let updatedEngineState = await speechEngine.state
            onSpeechEngineStateChange?(updatedEngineState)

            try Task.checkCancellation()
            guard sessionGeneration == generation else { return }

            let trimmedRaw = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard transcription.speechDetected, !trimmedRaw.isEmpty else {
                hotkeyService.isDictationActive = false
                if deliveryMode == .copyOnly {
                    if !typedSoFar.isEmpty {
                        finishCopyOnlyFallback(typedSoFar: typedSoFar)
                    } else {
                        resetLiveStreamingState()
                        hudController.hideImmediately()
                        state = .idle
                    }
                } else {
                    if !typedSoFar.isEmpty {
                        await textInsertionService.eraseTypedCharacters(
                            count: typedSoFar.count,
                            expectedTarget: expectedTarget
                        )
                    }
                    presentNoticeAndReturnToIdle(
                        title: "No speech detected",
                        detail: nil,
                        style: .info,
                        recoverableText: nil
                    )
                }
                return
            }

            var options = textProcessingOptionsProvider()
            options.isPartial = false
            if options.targetAppName == nil {
                options.targetAppName = expectedTarget?.localizedName
            }
            let processed = await textProcessingEngine.processAsync(transcription.text, options: options)

            try Task.checkCancellation()
            guard sessionGeneration == generation else { return }

            // Processing succeeded; Esc should no longer be captured once delivery begins.
            hotkeyService.isDictationActive = false

            switch deliveryMode {
            case .pasteAtCursor:
                state = .inserting

                let outcome = await deliverFinalPaste(
                    finalText: processed.processedText,
                    typedSoFar: typedSoFar,
                    expectedTarget: expectedTarget
                )

                guard !Task.isCancelled, sessionGeneration == generation else { return }

                let record = LastDictationRecord(
                    rawText: processed.rawText,
                    finalText: processed.processedText,
                    didApplyCleanup: processed.didApplyCleanup,
                    usedFallback: processed.usedFallback,
                    didApplyContextualAI: processed.didApplyContextualAI,
                    outcome: outcome,
                    timestamp: Date()
                )
                lastDictation = record
                onRecordCompleted?(record)

                presentInsertionOutcome(outcome, recoverableText: processed.processedText)

            case .copyOnly:
                finishCopyOnly(processed: processed, hadTypedText: !typedSoFar.isEmpty)
            }
        } catch is CancellationError {
            return
        } catch {
            let latestEngineState = await speechEngine.state
            onSpeechEngineStateChange?(latestEngineState)

            guard !Task.isCancelled, sessionGeneration == generation else { return }
            hotkeyService.isDictationActive = false
            if deliveryMode == .copyOnly && !typedSoFar.isEmpty {
                finishCopyOnlyFallback(typedSoFar: typedSoFar)
                return
            }
            presentNoticeAndReturnToIdle(
                title: "Transcription Failed",
                detail: error.localizedDescription,
                style: .error,
                recoverableText: nil
            )
        }
    }

    private func deliverFinalPaste(
        finalText: String,
        typedSoFar: String,
        expectedTarget: TargetAppSnapshot?
    ) async -> TextInsertionOutcome {
        guard liveTypingSupported else {
            return await textInsertionService.insert(finalText, expectedTarget: expectedTarget)
        }

        let delta = Self.computeIncrementalDelta(from: typedSoFar, to: finalText)
        if delta.eraseCount == 0 && delta.insertText.isEmpty {
            return .pasted
        }

        let applied = await textInsertionService.applyIncrementalDelta(
            eraseCount: delta.eraseCount,
            insertText: delta.insertText,
            expectedTarget: expectedTarget
        )
        if applied {
            return .pasted
        }

        if typedSoFar.isEmpty {
            return await textInsertionService.insert(finalText, expectedTarget: expectedTarget)
        }

        deliverToClipboard(finalText)
        return .copiedToClipboard(.pasteEventFailed)
    }

    private func finishCopyOnly(processed: TextProcessingResult, hadTypedText: Bool) {
        deliverToClipboard(processed.processedText)
        playSoundIfEnabled { $0.playCopied() }

        let outcome = TextInsertionOutcome.copiedToClipboard(.pasteEventFailed)
        let record = LastDictationRecord(
            rawText: processed.rawText,
            finalText: processed.processedText,
            didApplyCleanup: processed.didApplyCleanup,
            usedFallback: processed.usedFallback,
            didApplyContextualAI: processed.didApplyContextualAI,
            outcome: outcome,
            timestamp: Date()
        )
        lastDictation = record
        onRecordCompleted?(record)

        presentNoticeAndReturnToIdle(
            title: hadTypedText ? "Erased & copied to clipboard" : "Copied to clipboard",
            detail: "Press ⌘V to paste.",
            style: .info,
            recoverableText: processed.processedText
        )
    }

    private func finishCopyOnlyFallback(typedSoFar: String) {
        let fallbackResult = TextProcessingResult(
            rawText: typedSoFar,
            processedText: typedSoFar,
            didApplyCleanup: false,
            usedFallback: true,
            removedFillerCount: 0,
            didApplyContextualAI: false
        )
        finishCopyOnly(processed: fallbackResult, hadTypedText: true)
    }

    private func deliverToClipboard(_ text: String) {
        if let onCopyRecoveryText {
            onCopyRecoveryText(text)
        } else {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    }

    private func startModelLoadIfNeeded(
        asrDirectory: URL,
        vadModelDirectory: URL,
        generation: UInt64
    ) {
        modelLoadTask?.cancel()
        modelLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let engineState = await self.speechEngine.state
            switch engineState {
            case .ready, .transcribing:
                return
            case .loading:
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(50))
                    let current = await self.speechEngine.state
                    switch current {
                    case .ready, .transcribing:
                        return
                    case .loading:
                        continue
                    case .unloaded:
                        break
                    case let .failed(reason):
                        throw SpeechEngineError.modelLoadFailed(reason)
                    }
                    break
                }
                try Task.checkCancellation()
            case .unloaded, .failed:
                break
            }

            self.onSpeechEngineStateChange?(.loading)
            do {
                try await self.speechEngine.loadModels(
                    asrDirectory: asrDirectory,
                    vadModelDirectory: vadModelDirectory
                )
                let newState = await self.speechEngine.state
                self.onSpeechEngineStateChange?(newState)
            } catch {
                let newState = await self.speechEngine.state
                self.onSpeechEngineStateChange?(newState)
                throw error
            }
        }
    }

    private func startListeningTimer(generation: UInt64) {
        listeningTimerTask?.cancel()
        listeningTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: Self.hudMeterInterval)
                } catch {
                    break
                }
                guard !Task.isCancelled, let self, self.sessionGeneration == generation else {
                    break
                }
                self.pollAudioCaptureState(generation: generation)
            }
        }
    }

    private func startLiveStreamingLoop(generation: UInt64, expectedTarget: TargetAppSnapshot?) {
        liveStreamingTask?.cancel()
        liveStreamingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                do {
                    try await Task.sleep(for: self.liveStreamingInterval)
                } catch {
                    break
                }
                guard !Task.isCancelled,
                      self.sessionGeneration == generation,
                      !self.isStoppingCapture else {
                    break
                }
                guard case .listening = self.state else {
                    continue
                }
                await self.performLiveStreamingTick(
                    generation: generation,
                    expectedTarget: expectedTarget
                )
            }
        }
    }

    private func performLiveStreamingTick(
        generation: UInt64,
        expectedTarget: TargetAppSnapshot?
    ) async {
        guard !isPartialTranscriptionInFlight,
              sessionGeneration == generation,
              !isStoppingCapture,
              case .listening = state else {
            return
        }

        let engineState = await speechEngine.state
        guard case .ready = engineState else {
            return
        }
        guard !Task.isCancelled,
              sessionGeneration == generation,
              !isStoppingCapture,
              case .listening = state else {
            return
        }

        let samples = audioCaptureService.snapshotSamples()
        guard samples.count >= Self.minimumPartialSampleCount,
              samples.count - lastPartialSampleCount >= Self.minimumPartialDeltaSamples else {
            return
        }

        isPartialTranscriptionInFlight = true
        defer { isPartialTranscriptionInFlight = false }

        let request = TranscriptionRequest(
            samples: samples,
            sampleRate: AudioCaptureService.targetSampleRate
        )

        let partialResult: TranscriptionResult
        do {
            partialResult = try await speechEngine.transcribePartial(request)
        } catch {
            return
        }

        guard !Task.isCancelled,
              sessionGeneration == generation,
              !isStoppingCapture,
              case .listening = state else {
            return
        }

        let trimmedRaw = partialResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard partialResult.speechDetected, !trimmedRaw.isEmpty else {
            if committedCursorText.isEmpty {
                lastPartialSampleCount = samples.count
            }
            return
        }

        var options = textProcessingOptionsProvider()
        options.isPartial = true
        options.useContextualAI = false
        if options.targetAppName == nil {
            options.targetAppName = expectedTarget?.localizedName
        }

        let partialText: String
        do {
            partialText = try textProcessingEngine.process(partialResult.text, options: options).processedText
        } catch {
            partialText = trimmedRaw
        }

        guard !partialText.isEmpty else {
            if committedCursorText.isEmpty {
                lastPartialSampleCount = samples.count
            }
            return
        }

        hudController.viewModel.liveTranscriptPreview = partialText

        guard liveTypingSupported else {
            lastPartialSampleCount = samples.count
            lastPartialRawText = partialResult.text
            return
        }

        let delta = Self.computeIncrementalDelta(from: committedCursorText, to: partialText)
        guard delta.eraseCount > 0 || !delta.insertText.isEmpty else {
            lastPartialSampleCount = samples.count
            lastPartialRawText = partialResult.text
            return
        }

        let applied = await textInsertionService.applyIncrementalDelta(
            eraseCount: delta.eraseCount,
            insertText: delta.insertText,
            expectedTarget: expectedTarget
        )
        if applied {
            committedCursorText = partialText
            lastPartialSampleCount = samples.count
            lastPartialRawText = partialResult.text
        }
    }

    static func computeIncrementalDelta(from committed: String, to target: String) -> (eraseCount: Int, insertText: String) {
        var committedIdx = committed.startIndex
        var targetIdx = target.startIndex
        while committedIdx < committed.endIndex,
              targetIdx < target.endIndex,
              committed[committedIdx] == target[targetIdx] {
            committedIdx = committed.index(after: committedIdx)
            targetIdx = target.index(after: targetIdx)
        }
        let eraseCount = committed.distance(from: committedIdx, to: committed.endIndex)
        let insertText = String(target[targetIdx...])
        return (eraseCount, insertText)
    }

    private func resetLiveStreamingState() {
        liveTypingSupported = false
        committedCursorText = ""
        lastPartialSampleCount = 0
        lastPartialRawText = ""
        isPartialTranscriptionInFlight = false
        didPlayStartSound = false
        hudController.viewModel.liveTranscriptPreview = ""
    }

    private func pollAudioCaptureState(generation: UInt64) {
        guard sessionGeneration == generation else { return }
        switch state {
        case .arming, .listening:
            break
        default:
            return
        }

        if case let .failed(captureError) = audioCaptureService.state {
            sessionGeneration &+= 1
            listeningTimerTask?.cancel()
            listeningTimerTask = nil
            liveStreamingTask?.cancel()
            liveStreamingTask = nil
            hotkeyService.isDictationActive = false
            activeTargetApp = nil
            presentNoticeAndReturnToIdle(
                title: "Microphone Interrupted",
                detail: captureError.localizedDescription,
                style: .error,
                recoverableText: nil
            )
            return
        }

        if audioCaptureService.hasReceivedAudioFrames || audioCaptureService.state == .recording {
            let elapsed = audioCaptureService.recordingDuration
            let level = normalizedLevel(fromRMS: audioCaptureService.currentRMS)
            state = .listening(elapsedSeconds: elapsed)
            hudController.updateListening(elapsed: elapsed, level: level)
            playListeningStartedIfNeeded()
        }
    }

    private func playListeningStartedIfNeeded() {
        guard !didPlayStartSound else { return }
        didPlayStartSound = true
        playSoundIfEnabled { $0.playListeningStarted() }
    }

    private func playSoundIfEnabled(_ action: (any SoundFeedbackProviding) -> Void) {
        guard isSoundEffectsEnabled() else { return }
        action(soundFeedback)
    }

    private func presentInsertionOutcome(_ outcome: TextInsertionOutcome, recoverableText: String) {
        switch outcome {
        case .pasted:
            playSoundIfEnabled { $0.playFinished() }
            resetLiveStreamingState()
            hudController.showSuccess("Inserted")
            state = .idle
        case let .copiedToClipboard(reason):
            let detail: String = switch reason {
            case .accessibilityDenied:
                "Press ⌘V to paste. Grant Accessibility access for auto-paste."
            case .postEventDenied:
                "Press ⌘V to paste. Allow event posting for auto-paste."
            case .pasteEventFailed:
                "Press ⌘V to paste into the target app."
            }
            presentNoticeAndReturnToIdle(
                title: "Copied to clipboard",
                detail: detail,
                style: .info,
                recoverableText: recoverableText
            )
        case let .failed(reason):
            let (title, detail, style): (String, String, HUDNoticeStyle) = switch reason {
            case .securePasswordField:
                ("Password field detected", "Auto-paste is disabled in password fields. Transcript saved.", .warning)
            case .secureEventInputActive:
                ("Secure Input enabled", "Auto-paste blocked by the active app. Transcript saved.", .warning)
            case .focusChanged:
                ("Focus changed", "Target app changed before pasting. Transcript saved.", .warning)
            case .targetAppUnavailable:
                ("Target app unavailable", "No active app found. Transcript saved.", .warning)
            case .noFocusedElement, .nonEditableElement:
                ("No editable text field", "Focus an editable field or copy the transcript.", .warning)
            case .clipboardWriteFailed:
                ("Clipboard unavailable", "Could not copy transcript to clipboard. Transcript saved.", .error)
            case .emptyText:
                ("No speech detected", "", .info)
            }
            presentNoticeAndReturnToIdle(
                title: title,
                detail: detail.isEmpty ? nil : detail,
                style: style,
                recoverableText: reason == .emptyText ? nil : recoverableText
            )
        }
    }

    private func presentShortCaptureNotice() {
        switch hotkeyService.triggerMode {
        case .hold:
            presentNoticeAndReturnToIdle(
                title: "Hold ⌥Space while speaking",
                detail: "Keep holding the shortcut until you finish speaking.",
                style: .info,
                recoverableText: nil,
                autoHideAfter: 2.0
            )
        case .toggle:
            presentNoticeAndReturnToIdle(
                title: "Speak a little longer",
                detail: "Press ⌥Space to start, speak, then press ⌥Space again to paste.",
                style: .info,
                recoverableText: nil,
                autoHideAfter: 2.0
            )
        }
    }

    private func presentNoticeAndReturnToIdle(
        title: String,
        detail: String?,
        style: HUDNoticeStyle,
        recoverableText: String?,
        autoHideAfter: TimeInterval? = nil
    ) {
        resetLiveStreamingState()
        state = .notice(title)
        hudController.showNotice(
            title: title,
            detail: detail,
            style: style,
            recoverableText: recoverableText,
            autoHideAfter: autoHideAfter
        )
        state = .idle
    }

    private func verifiedModelDirectories() -> (asr: URL, vad: URL)? {
        if case let .ready(asr, vad) = modelManager.state {
            return (asr, vad)
        }
        guard modelManager.checkLocalAvailability(),
              case let .ready(asr, vad) = modelManager.state else {
            return nil
        }
        return (asr, vad)
    }

    private func normalizedLevel(fromRMS rms: Float) -> Float {
        guard rms.isFinite else { return 0 }
        return min(max(rms * 5.0, 0), 1)
    }
}

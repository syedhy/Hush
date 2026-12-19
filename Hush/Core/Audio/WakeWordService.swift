import Accelerate
import AVFoundation
import CoreAudio
import Foundation
import Observation
import os
import Speech

/// Lifecycle states for the opt-in, on-device wake word listener.
enum WakeWordState: Equatable, Sendable {
    case disabled
    case stopped
    case listening
    case pausedForDictation
    case error(String)
}

/// Typed errors surfaced by `WakeWordService`.
enum WakeWordError: LocalizedError, Equatable, Sendable {
    case speechPermissionDenied
    case microphonePermissionDenied
    case onDeviceRecognitionUnavailable
    case audioEngineFailed(String)

    var errorDescription: String? {
        switch self {
        case .speechPermissionDenied:
            return "Speech recognition permission is required for the wake word. Enable Hush in System Settings → Privacy & Security → Speech Recognition."
        case .microphonePermissionDenied:
            return "Microphone permission is required for the wake word. Enable Hush in System Settings → Privacy & Security → Microphone."
        case .onDeviceRecognitionUnavailable:
            return "On-device speech recognition isn't available right now. Hush never sends wake word audio to Apple's servers—enable Dictation in System Settings → Keyboard → Dictation to download the on-device model."
        case .audioEngineFailed(let detail):
            return "Wake word audio listener failed to start: \(detail)"
        }
    }
}

/// Abstraction for the wake word service so coordinators and unit tests can mock cleanly.
@MainActor
protocol WakeWordListening: AnyObject {
    var isEnabled: Bool { get set }
    var wakePhrase: String { get set }
    var isListening: Bool { get }
    var isPausedForDictation: Bool { get }
    var usingBuiltInMicForBluetoothProtection: Bool { get }
    var preferBuiltInMicWhenBluetoothConnected: Bool { get set }
    var statusError: String? { get }
    var onWakePhraseDetected: (@MainActor () -> Void)? { get set }

    func requestAuthorizationAndStart() async -> Bool
    func start()
    func pauseForDictation()
    func resumeAfterDictation()
    func stop()
}

/// Thread-safe handle wrapping an active wake word audio pipeline for teardown and burst control.
final class WakeWordPipelineHandle: @unchecked Sendable {
    let observedObject: AnyObject?
    private let onCancelActiveBurst: @Sendable () -> Void
    private let onUpdateWakePhrase: @Sendable (String) -> Void
    private let onStop: @Sendable () -> Void

    init(
        observedObject: AnyObject?,
        onCancelActiveBurst: @escaping @Sendable () -> Void = {},
        onUpdateWakePhrase: @escaping @Sendable (String) -> Void = { _ in },
        onStop: @escaping @Sendable () -> Void
    ) {
        self.observedObject = observedObject
        self.onCancelActiveBurst = onCancelActiveBurst
        self.onUpdateWakePhrase = onUpdateWakePhrase
        self.onStop = onStop
    }

    func cancelActiveBurst() {
        onCancelActiveBurst()
    }

    func updateWakePhrase(_ phrase: String) {
        onUpdateWakePhrase(phrase)
    }

    func stop() {
        onStop()
    }
}

/// Opt-in, 100% on-device wake word detector using a lightweight VAD gate over `AVAudioEngine`
/// and Apple's on-device `SFSpeechRecognizer`. Never sends audio to remote servers and stays
/// strictly disabled by default.
@MainActor
@Observable
final class WakeWordService: WakeWordListening, AppResource {
    typealias SpeechAuthorizationStatusProvider = @Sendable () -> SFSpeechRecognizerAuthorizationStatus
    typealias SpeechAuthorizationRequester = @Sendable () async -> SFSpeechRecognizerAuthorizationStatus
    typealias MicrophoneAuthorizationStatusProvider = @Sendable () -> AVAuthorizationStatus
    typealias MicrophoneAuthorizationRequester = @Sendable () async -> Bool
    typealias OnDeviceAvailabilityChecker = @Sendable () -> Bool
    typealias BluetoothConnectedProvider = @Sendable () -> Bool
    typealias BuiltInMicIDProvider = @Sendable () -> AudioDeviceID?
    typealias ClockProvider = @Sendable () -> TimeInterval
    typealias PipelineStarter = @Sendable (
        _ explicitInputDeviceID: AudioDeviceID?,
        _ wakePhrase: String,
        _ onSpeechBurstChanged: @escaping @Sendable (_ isActive: Bool) -> Void,
        _ onTranscript: @escaping @Sendable (_ transcript: String, _ isFinal: Bool) -> Void,
        _ onPipelineError: @escaping @Sendable (_ message: String) -> Void
    ) throws -> WakeWordPipelineHandle

    nonisolated static let defaultWakePhrase = "Hey Hush"
    nonisolated static let wakePhraseDefaultsKey = "hush.wakeWord.phrase"
    nonisolated static let enabledDefaultsKey = "hush.wakeWord.enabled"

    nonisolated static let speechRMSThreshold: Float = 0.014
    nonisolated static let preRollDurationSeconds: TimeInterval = 0.22
    nonisolated static let endOfSpeechSilenceSeconds: TimeInterval = 0.55
    nonisolated static let maxBurstDurationSeconds: TimeInterval = 3.0
    nonisolated static let defaultCooldownSeconds: TimeInterval = 1.8

    nonisolated private static let tapBufferSize: AVAudioFrameCount = 1_024
    nonisolated private static let defaultWakePhraseTokens: [String] = ["hey", "hush"]
    nonisolated private static let defaultWakePhraseVariants: [[String]] = [
        ["hey", "hush"],
        ["hey", "hus"],
        ["hay", "hush"],
        ["hi", "hush"]
    ]

    var isEnabled: Bool {
        didSet {
            userDefaults?.set(isEnabled, forKey: Self.enabledDefaultsKey)
            if !isEnabled {
                stopPipeline(preservePausedFlag: false)
                statusError = nil
                state = .disabled
            } else if state == .disabled {
                state = isPausedForDictation ? .pausedForDictation : .stopped
            }
        }
    }

    var wakePhrase: String {
        didSet {
            let sanitized = Self.sanitizedWakePhrase(wakePhrase)
            if wakePhrase != sanitized {
                wakePhrase = sanitized
            }
            userDefaults?.set(sanitized, forKey: Self.wakePhraseDefaultsKey)
            pipelineHandle?.updateWakePhrase(sanitized)
        }
    }

    var preferBuiltInMicWhenBluetoothConnected: Bool = true
    var onWakePhraseDetected: (@MainActor () -> Void)?

    private(set) var state: WakeWordState = .disabled
    private(set) var isPausedForDictation: Bool = false
    private(set) var usingBuiltInMicForBluetoothProtection: Bool = false
    private(set) var isSpeechBurstActive: Bool = false
    private(set) var statusError: String?

    var isListening: Bool {
        state == .listening
    }

    @ObservationIgnored
    private let userDefaults: UserDefaults?

    @ObservationIgnored
    private let speechAuthorizationStatusProvider: SpeechAuthorizationStatusProvider

    @ObservationIgnored
    private let speechAuthorizationRequester: SpeechAuthorizationRequester

    @ObservationIgnored
    private let microphoneAuthorizationStatusProvider: MicrophoneAuthorizationStatusProvider

    @ObservationIgnored
    private let microphoneAuthorizationRequester: MicrophoneAuthorizationRequester

    @ObservationIgnored
    private let onDeviceAvailabilityChecker: OnDeviceAvailabilityChecker

    @ObservationIgnored
    private let isBluetoothConnectedProvider: BluetoothConnectedProvider

    @ObservationIgnored
    private let builtInMicIDProvider: BuiltInMicIDProvider

    @ObservationIgnored
    private let pipelineStarter: PipelineStarter

    @ObservationIgnored
    private let clock: ClockProvider

    @ObservationIgnored
    private let cooldownSeconds: TimeInterval

    @ObservationIgnored
    private let configChangeRetryDelay: Duration

    @ObservationIgnored
    private var pipelineHandle: WakeWordPipelineHandle?

    @ObservationIgnored
    private var configChangeTask: Task<Void, Never>?

    @ObservationIgnored
    private var configRestartTask: Task<Void, Never>?

    @ObservationIgnored
    private var sessionID: UInt64 = 0

    @ObservationIgnored
    private var lastTriggerTime: TimeInterval?

    init(
        userDefaults: UserDefaults? = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? .standard : nil,
        speechAuthorizationStatusProvider: @escaping SpeechAuthorizationStatusProvider = {
            SFSpeechRecognizer.authorizationStatus()
        },
        speechAuthorizationRequester: @escaping SpeechAuthorizationRequester = {
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status)
                }
            }
        },
        microphoneAuthorizationStatusProvider: @escaping MicrophoneAuthorizationStatusProvider = {
            AVCaptureDevice.authorizationStatus(for: .audio)
        },
        microphoneAuthorizationRequester: @escaping MicrophoneAuthorizationRequester = {
            await AVCaptureDevice.requestAccess(for: .audio)
        },
        onDeviceAvailabilityChecker: @escaping OnDeviceAvailabilityChecker = {
            WakeWordService.resolveOnDeviceRecognizer() != nil
        },
        isBluetoothConnectedProvider: @escaping BluetoothConnectedProvider = {
            AudioCaptureService.isBluetoothAudioDeviceConnected()
        },
        builtInMicIDProvider: @escaping BuiltInMicIDProvider = {
            AudioCaptureService.builtInMicrophoneDeviceID()
        },
        pipelineStarter: PipelineStarter? = nil,
        clock: @escaping ClockProvider = { CFAbsoluteTimeGetCurrent() },
        cooldownSeconds: TimeInterval = WakeWordService.defaultCooldownSeconds,
        configChangeRetryDelay: Duration = .milliseconds(150)
    ) {
        self.userDefaults = userDefaults
        self.speechAuthorizationStatusProvider = speechAuthorizationStatusProvider
        self.speechAuthorizationRequester = speechAuthorizationRequester
        self.microphoneAuthorizationStatusProvider = microphoneAuthorizationStatusProvider
        self.microphoneAuthorizationRequester = microphoneAuthorizationRequester
        self.onDeviceAvailabilityChecker = onDeviceAvailabilityChecker
        self.isBluetoothConnectedProvider = isBluetoothConnectedProvider
        self.builtInMicIDProvider = builtInMicIDProvider
        self.pipelineStarter = pipelineStarter ?? { explicitDeviceID, phrase, onBurst, onTranscript, onError in
            try WakeWordService.startLivePipeline(
                explicitInputDeviceID: explicitDeviceID,
                wakePhrase: phrase,
                onSpeechBurstChanged: onBurst,
                onTranscript: onTranscript,
                onPipelineError: onError
            )
        }
        self.clock = clock
        self.cooldownSeconds = cooldownSeconds
        self.configChangeRetryDelay = configChangeRetryDelay

        let persistedEnabled = userDefaults?.bool(forKey: Self.enabledDefaultsKey) ?? false
        let persistedPhrase = userDefaults?.string(forKey: Self.wakePhraseDefaultsKey)
        self.isEnabled = persistedEnabled
        self.wakePhrase = Self.sanitizedWakePhrase(persistedPhrase)
        self.state = persistedEnabled ? .stopped : .disabled
    }

    deinit {
        configChangeTask?.cancel()
        configRestartTask?.cancel()
        pipelineHandle?.stop()
    }

    // MARK: - Public Lifecycle

    /// Requests Speech Recognition and Microphone permissions (only when the user opts in),
    /// verifies on-device recognition availability, enables the wake word, and starts listening.
    func requestAuthorizationAndStart() async -> Bool {
        let speechStatus: SFSpeechRecognizerAuthorizationStatus
        let currentSpeech = speechAuthorizationStatusProvider()
        if currentSpeech == .notDetermined {
            speechStatus = await speechAuthorizationRequester()
        } else {
            speechStatus = currentSpeech
        }

        guard speechStatus == .authorized else {
            failAndDisable(with: WakeWordError.speechPermissionDenied.localizedDescription)
            return false
        }

        let currentMic = microphoneAuthorizationStatusProvider()
        let micAuthorized: Bool
        switch currentMic {
        case .authorized:
            micAuthorized = true
        case .notDetermined:
            micAuthorized = await microphoneAuthorizationRequester()
        default:
            micAuthorized = false
        }

        guard micAuthorized else {
            failAndDisable(with: WakeWordError.microphonePermissionDenied.localizedDescription)
            return false
        }

        guard onDeviceAvailabilityChecker() else {
            failAndDisable(with: WakeWordError.onDeviceRecognitionUnavailable.localizedDescription)
            return false
        }

        statusError = nil
        isEnabled = true
        start()
        return state == .listening || state == .pausedForDictation
    }

    /// Starts the lightweight VAD-gated wake word listener if enabled and authorized.
    func start() {
        guard isEnabled else {
            stopPipeline(preservePausedFlag: false)
            state = .disabled
            return
        }

        guard !isPausedForDictation else {
            state = .pausedForDictation
            return
        }

        if state == .listening, pipelineHandle != nil {
            return
        }

        guard speechAuthorizationStatusProvider() == .authorized else {
            let message = WakeWordError.speechPermissionDenied.localizedDescription
            statusError = message
            state = .error(message)
            return
        }

        guard microphoneAuthorizationStatusProvider() == .authorized else {
            let message = WakeWordError.microphonePermissionDenied.localizedDescription
            statusError = message
            state = .error(message)
            return
        }

        guard onDeviceAvailabilityChecker() else {
            let message = WakeWordError.onDeviceRecognitionUnavailable.localizedDescription
            statusError = message
            state = .error(message)
            return
        }

        startPipelineSession()
    }

    /// Temporarily releases the microphone while active dictation is running.
    func pauseForDictation() {
        guard !isPausedForDictation else { return }
        isPausedForDictation = true
        if state == .listening || pipelineHandle != nil {
            stopPipeline(preservePausedFlag: true)
            state = .pausedForDictation
        }
    }

    /// Resumes wake word listening after dictation completes if wake word is still enabled.
    func resumeAfterDictation() {
        guard isPausedForDictation else { return }
        isPausedForDictation = false
        guard isEnabled else {
            state = .disabled
            return
        }
        start()
    }

    /// Stops listening and releases the audio engine and any active recognition task.
    func stop() {
        stopPipeline(preservePausedFlag: false)
        state = isEnabled ? .stopped : .disabled
    }

    /// `AppResource` teardown hook invoked on app termination.
    func stopAndCleanUp() {
        stop()
    }

    // MARK: - Pure Static Helpers

    /// Returns `true` if `transcript` contains `wakePhrase` on word boundaries (case/punctuation-insensitive).
    /// Supports tight phonetically close variants for the default `"Hey Hush"` phrase and exact token
    /// sequence matching for custom wake phrases.
    nonisolated static func matchesWakePhrase(transcript: String, wakePhrase: String) -> Bool {
        let targetTokens = normalizedTokens(from: wakePhrase)
        guard !targetTokens.isEmpty else { return false }

        let transcriptTokens = normalizedTokens(from: transcript)
        guard !transcriptTokens.isEmpty else { return false }

        if targetTokens == defaultWakePhraseTokens {
            return defaultWakePhraseVariants.contains { variant in
                containsTokenSequence(transcriptTokens, sequence: variant)
            }
        }

        return containsTokenSequence(transcriptTokens, sequence: targetTokens)
    }

    /// Normalizes a user-configured wake phrase, falling back to `"Hey Hush"` when blank.
    nonisolated static func sanitizedWakePhrase(_ rawValue: String?) -> String {
        let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? defaultWakePhrase : trimmed
    }

    /// Builds contextual phrase hints to improve on-device recognition accuracy.
    nonisolated static func contextualStrings(for wakePhrase: String) -> [String] {
        let sanitized = sanitizedWakePhrase(wakePhrase)
        let tokens = normalizedTokens(from: sanitized)
        if tokens == defaultWakePhraseTokens {
            return [defaultWakePhrase, "Hush"]
        }
        return [sanitized]
    }

    /// Evaluates a recognized transcript against active state, wake phrase, and cooldown window.
    /// Returns `true` when the wake callback fired.
    @discardableResult
    func processRecognizedTranscript(_ transcript: String) -> Bool {
        guard isEnabled, state == .listening, !isPausedForDictation else {
            return false
        }
        guard Self.matchesWakePhrase(transcript: transcript, wakePhrase: wakePhrase) else {
            return false
        }

        let now = clock()
        if let lastTriggerTime, (now - lastTriggerTime) < cooldownSeconds {
            return false
        }

        lastTriggerTime = now
        pipelineHandle?.cancelActiveBurst()
        isSpeechBurstActive = false
        onWakePhraseDetected?()
        return true
    }

    // MARK: - Private Helpers

    private func failAndDisable(with message: String) {
        stopPipeline(preservePausedFlag: false)
        isEnabled = false
        statusError = message
        state = .error(message)
    }

    private func startPipelineSession() {
        stopPipeline(preservePausedFlag: false)
        sessionID &+= 1
        let activeSessionID = sessionID

        let shouldProtectBluetooth = preferBuiltInMicWhenBluetoothConnected && isBluetoothConnectedProvider()
        let explicitDeviceID = shouldProtectBluetooth ? builtInMicIDProvider() : nil
        usingBuiltInMicForBluetoothProtection = (explicitDeviceID != nil)

        do {
            let handle = try pipelineStarter(
                explicitDeviceID,
                wakePhrase,
                { [weak self] isActive in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionID == activeSessionID, self.state == .listening else { return }
                        self.isSpeechBurstActive = isActive
                    }
                },
                { [weak self] transcript, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionID == activeSessionID else { return }
                        _ = self.processRecognizedTranscript(transcript)
                    }
                },
                { [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionID == activeSessionID, self.state == .listening else { return }
                        self.stopPipeline(preservePausedFlag: false)
                        self.statusError = message
                        self.state = .error(message)
                    }
                }
            )

            pipelineHandle = handle
            statusError = nil
            state = .listening
            observeConfigurationChanges(for: handle.observedObject, sessionID: activeSessionID)
        } catch {
            usingBuiltInMicForBluetoothProtection = false
            let message = (error as? WakeWordError)?.localizedDescription
                ?? WakeWordError.audioEngineFailed(error.localizedDescription).localizedDescription
            statusError = message
            state = .error(message)
        }
    }

    private func stopPipeline(preservePausedFlag: Bool) {
        sessionID &+= 1
        configChangeTask?.cancel()
        configChangeTask = nil
        configRestartTask?.cancel()
        configRestartTask = nil

        if let handle = pipelineHandle {
            pipelineHandle = nil
            handle.stop()
        }

        if !preservePausedFlag {
            isPausedForDictation = false
        }
        usingBuiltInMicForBluetoothProtection = false
        isSpeechBurstActive = false
    }

    private func observeConfigurationChanges(for targetObject: AnyObject?, sessionID activeSessionID: UInt64) {
        configChangeTask?.cancel()
        guard let targetObject else {
            configChangeTask = nil
            return
        }

        let notifications = AsyncStream<Void> { continuation in
            nonisolated(unsafe) let token = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: targetObject,
                queue: nil
            ) { _ in
                continuation.yield()
                continuation.finish()
            }
            continuation.onTermination = { _ in
                NotificationCenter.default.removeObserver(token)
            }
        }

        configChangeTask = Task { @MainActor [weak self] in
            for await _ in notifications {
                guard !Task.isCancelled else { break }
                self?.scheduleConfigurationRestart(forSession: activeSessionID)
                break
            }
        }
    }

    private func scheduleConfigurationRestart(forSession activeSessionID: UInt64) {
        guard sessionID == activeSessionID,
              isEnabled,
              !isPausedForDictation,
              state == .listening else {
            return
        }

        configRestartTask?.cancel()
        let retryDelay = configChangeRetryDelay
        configRestartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if retryDelay > .zero {
                try? await Task.sleep(for: retryDelay)
            }
            guard !Task.isCancelled,
                  self.sessionID == activeSessionID,
                  self.isEnabled,
                  !self.isPausedForDictation,
                  self.state == .listening else {
                return
            }
            self.startPipelineSession()
        }
    }

    nonisolated private static func normalizedTokens(from text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    nonisolated private static func containsTokenSequence(_ tokens: [String], sequence: [String]) -> Bool {
        guard !sequence.isEmpty, tokens.count >= sequence.count else { return false }
        let maxStart = tokens.count - sequence.count
        for start in 0...maxStart {
            var matched = true
            for offset in 0..<sequence.count where tokens[start + offset] != sequence[offset] {
                matched = false
                break
            }
            if matched {
                return true
            }
        }
        return false
    }

    nonisolated private static func resolveOnDeviceRecognizer() -> SFSpeechRecognizer? {
        if let current = SFSpeechRecognizer(locale: Locale.current), current.supportsOnDeviceRecognition {
            return current
        }
        if let englishUS = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), englishUS.supportsOnDeviceRecognition {
            return englishUS
        }
        return nil
    }

    nonisolated private static func setInputDeviceID(_ deviceID: AudioDeviceID, on inputNode: AVAudioInputNode) throws {
        if #available(macOS 27.0, *) {
            try inputNode.withAUAudioUnit { auAudioUnit in
                try auAudioUnit.setDeviceID(deviceID)
            }
        } else {
            try inputNode.auAudioUnit.setDeviceID(deviceID)
        }
    }

    nonisolated private static func startLivePipeline(
        explicitInputDeviceID: AudioDeviceID?,
        wakePhrase: String,
        onSpeechBurstChanged: @escaping @Sendable (_ isActive: Bool) -> Void,
        onTranscript: @escaping @Sendable (_ transcript: String, _ isFinal: Bool) -> Void,
        onPipelineError: @escaping @Sendable (_ message: String) -> Void
    ) throws -> WakeWordPipelineHandle {
        guard let recognizer = resolveOnDeviceRecognizer() else {
            throw WakeWordError.onDeviceRecognitionUnavailable
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if let explicitInputDeviceID {
            do {
                try setInputDeviceID(explicitInputDeviceID, on: inputNode)
            } catch {
                throw WakeWordError.audioEngineFailed(
                    "Unable to pin wake word listener to built-in microphone: \(error.localizedDescription)"
                )
            }
        }

        let inputFormat = inputNode.inputFormat(forBus: 0)
        let outputFormat = inputNode.outputFormat(forBus: 0)
        let tapFormat: AVAudioFormat
        if inputFormat.sampleRate > 0, inputFormat.channelCount > 0, inputFormat.commonFormat == .pcmFormatFloat32 {
            tapFormat = inputFormat
        } else if outputFormat.sampleRate > 0, outputFormat.channelCount > 0 {
            tapFormat = outputFormat
        } else {
            throw WakeWordError.audioEngineFailed(
                "Invalid audio input format (\(inputFormat.sampleRate) Hz, \(inputFormat.channelCount) ch)."
            )
        }

        let pipeline = WakeWordAudioPipeline(
            engine: engine,
            recognizer: recognizer,
            initialWakePhrase: wakePhrase,
            sampleRate: tapFormat.sampleRate,
            onSpeechBurstChanged: onSpeechBurstChanged,
            onTranscript: onTranscript,
            onPipelineError: onPipelineError
        )

        installVADTap(on: inputNode, bufferSize: tapBufferSize, format: tapFormat, pipeline: pipeline)

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            engine.stop()
            throw WakeWordError.audioEngineFailed(error.localizedDescription)
        }

        return WakeWordPipelineHandle(
            observedObject: engine,
            onCancelActiveBurst: { pipeline.cancelActiveBurst() },
            onUpdateWakePhrase: { phrase in pipeline.updateWakePhrase(phrase) },
            onStop: { pipeline.stop() }
        )
    }

    /// Installs the VAD tap in a strictly `nonisolated` context so Swift 6 never inserts
    /// `@MainActor` queue assertions onto CoreAudio's real-time callback thread.
    nonisolated private static func installVADTap(
        on inputNode: AVAudioInputNode,
        bufferSize: AVAudioFrameCount,
        format: AVAudioFormat,
        pipeline: WakeWordAudioPipeline
    ) {
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: format) { buffer, _ in
            pipeline.handleAudioBuffer(buffer)
        }
    }
}

// MARK: - Private On-Device VAD-Gated Pipeline

private struct SendablePCMBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

private struct VADTapState: Sendable {
    var isStopped: Bool = false
    var isBurstActive: Bool = false
    var burstStartTime: CFAbsoluteTime = 0
    var lastSpeechTime: CFAbsoluteTime = 0
    var preRollBuffers: [SendablePCMBuffer] = []
    var preRollFrameCount: Int = 0
    let maxPreRollFrames: Int
}

/// Owns the live `AVAudioEngine` and serializes on-device `SFSpeechRecognizer` bursts on a utility queue.
/// During silence, no recognition request exists (near-zero CPU).
private final class WakeWordAudioPipeline: @unchecked Sendable {
    private let engine: AVAudioEngine
    private let recognizer: SFSpeechRecognizer
    private let queue = DispatchQueue(label: "com.hyder.Hush.WakeWordPipeline", qos: .utility)
    private let vadLock: OSAllocatedUnfairLock<VADTapState>
    private let onSpeechBurstChanged: @Sendable (_ isActive: Bool) -> Void
    private let onTranscript: @Sendable (_ transcript: String, _ isFinal: Bool) -> Void
    private let onPipelineError: @Sendable (_ message: String) -> Void

    // Accessed strictly on `queue`.
    private var wakePhrase: String
    private var activeRequest: SFSpeechAudioBufferRecognitionRequest?
    private var activeTask: SFSpeechRecognitionTask?
    private var burstEndTimeoutWorkItem: DispatchWorkItem?
    private var burstGeneration: UInt64 = 0
    private var isStopped: Bool = false

    init(
        engine: AVAudioEngine,
        recognizer: SFSpeechRecognizer,
        initialWakePhrase: String,
        sampleRate: Double,
        onSpeechBurstChanged: @escaping @Sendable (_ isActive: Bool) -> Void,
        onTranscript: @escaping @Sendable (_ transcript: String, _ isFinal: Bool) -> Void,
        onPipelineError: @escaping @Sendable (_ message: String) -> Void
    ) {
        self.engine = engine
        self.recognizer = recognizer
        self.wakePhrase = initialWakePhrase
        let maxPreRollFrames = max(1, Int(sampleRate * WakeWordService.preRollDurationSeconds))
        self.vadLock = OSAllocatedUnfairLock(initialState: VADTapState(maxPreRollFrames: maxPreRollFrames))
        self.onSpeechBurstChanged = onSpeechBurstChanged
        self.onTranscript = onTranscript
        self.onPipelineError = onPipelineError
    }

    func handleAudioBuffer(_ inputBuffer: AVAudioPCMBuffer) {
        guard inputBuffer.frameLength > 0 else { return }

        let rms = Self.computeRMS(of: inputBuffer)
        let isSpeech = rms >= WakeWordService.speechRMSThreshold
        let now = CFAbsoluteTimeGetCurrent()

        guard let cloned = Self.clonePCMBuffer(inputBuffer) else { return }
        let sendableBuffer = SendablePCMBuffer(buffer: cloned)

        enum TapAction {
            case none
            case startBurst([SendablePCMBuffer])
            case append(SendablePCMBuffer)
            case finishBurst(SendablePCMBuffer)
        }

        let action: TapAction = vadLock.withLock { state in
            guard !state.isStopped else { return .none }

            if !state.isBurstActive {
                state.preRollBuffers.append(sendableBuffer)
                state.preRollFrameCount += Int(sendableBuffer.buffer.frameLength)
                while state.preRollFrameCount > state.maxPreRollFrames, state.preRollBuffers.count > 1 {
                    let dropped = state.preRollBuffers.removeFirst()
                    state.preRollFrameCount -= Int(dropped.buffer.frameLength)
                }

                guard isSpeech else {
                    return .none
                }

                let initial = state.preRollBuffers
                state.preRollBuffers.removeAll(keepingCapacity: true)
                state.preRollFrameCount = 0
                state.isBurstActive = true
                state.burstStartTime = now
                state.lastSpeechTime = now
                return .startBurst(initial)
            }

            if isSpeech {
                state.lastSpeechTime = now
            }

            let silenceElapsed = now - state.lastSpeechTime
            let burstElapsed = now - state.burstStartTime
            if silenceElapsed >= WakeWordService.endOfSpeechSilenceSeconds
                || burstElapsed >= WakeWordService.maxBurstDurationSeconds {
                state.isBurstActive = false
                state.preRollBuffers.removeAll(keepingCapacity: true)
                state.preRollFrameCount = 0
                return .finishBurst(sendableBuffer)
            }

            return .append(sendableBuffer)
        }

        switch action {
        case .none:
            break
        case .startBurst(let initialBuffers):
            queue.async { [weak self] in
                self?.startRecognitionBurst(initialBuffers: initialBuffers)
            }
        case .append(let payload):
            queue.async { [weak self] in
                self?.activeRequest?.append(payload.buffer)
            }
        case .finishBurst(let payload):
            queue.async { [weak self] in
                self?.finishRecognitionBurst(trailingBuffer: payload)
            }
        }
    }

    func updateWakePhrase(_ phrase: String) {
        queue.async { [weak self] in
            self?.wakePhrase = phrase
        }
    }

    func cancelActiveBurst() {
        vadLock.withLock { state in
            state.isBurstActive = false
            state.preRollBuffers.removeAll(keepingCapacity: true)
            state.preRollFrameCount = 0
        }
        queue.async { [weak self] in
            self?.tearDownActiveBurstOnQueue(emitInactive: false)
        }
    }

    func stop() {
        let shouldStop = vadLock.withLock { state -> Bool in
            guard !state.isStopped else { return false }
            state.isStopped = true
            state.isBurstActive = false
            state.preRollBuffers.removeAll(keepingCapacity: false)
            state.preRollFrameCount = 0
            return true
        }
        guard shouldStop else { return }

        queue.async {
            self.isStopped = true
            self.tearDownActiveBurstOnQueue(emitInactive: false)
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
        }
    }

    private func startRecognitionBurst(initialBuffers: [SendablePCMBuffer]) {
        guard !isStopped else { return }

        // Double-check on-device guarantee right before opening every request.
        guard recognizer.supportsOnDeviceRecognition else {
            onPipelineError(WakeWordError.onDeviceRecognitionUnavailable.localizedDescription)
            return
        }

        tearDownActiveBurstOnQueue(emitInactive: false)

        burstGeneration &+= 1
        let generation = burstGeneration

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = false
        request.contextualStrings = WakeWordService.contextualStrings(for: wakePhrase)

        for item in initialBuffers {
            request.append(item.buffer)
        }

        activeRequest = request
        onSpeechBurstChanged(true)

        activeTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let hasError = (error != nil)
            self.queue.async { [weak self] in
                guard let self, !self.isStopped, self.burstGeneration == generation else { return }
                if let transcript, !transcript.isEmpty {
                    self.onTranscript(transcript, isFinal)
                }
                if isFinal || hasError {
                    self.tearDownActiveBurstOnQueue(emitInactive: true)
                }
            }
        }
    }

    private func finishRecognitionBurst(trailingBuffer: SendablePCMBuffer) {
        guard !isStopped, let request = activeRequest else {
            onSpeechBurstChanged(false)
            return
        }

        let generation = burstGeneration
        request.append(trailingBuffer.buffer)
        request.endAudio()

        burstEndTimeoutWorkItem?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped, self.burstGeneration == generation else { return }
            self.tearDownActiveBurstOnQueue(emitInactive: true)
        }
        burstEndTimeoutWorkItem = timeout
        queue.asyncAfter(deadline: .now() + 0.9, execute: timeout)
    }

    private func tearDownActiveBurstOnQueue(emitInactive: Bool) {
        burstEndTimeoutWorkItem?.cancel()
        burstEndTimeoutWorkItem = nil
        activeRequest?.endAudio()
        activeRequest = nil
        activeTask?.cancel()
        activeTask = nil
        burstGeneration &+= 1
        if emitInactive {
            onSpeechBurstChanged(false)
        }
    }

    private static func computeRMS(of buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0, let channelData = buffer.floatChannelData else {
            return 0
        }
        let channelCount = Int(buffer.format.channelCount)
        guard channelCount > 0 else { return 0 }

        if channelCount == 1 {
            return vDSP.rootMeanSquare(UnsafeBufferPointer(start: channelData[0], count: frameCount))
        }

        var maxRMS: Float = 0
        for ch in 0..<channelCount {
            let rms = vDSP.rootMeanSquare(UnsafeBufferPointer(start: channelData[ch], count: frameCount))
            if rms > maxRMS {
                maxRMS = rms
            }
        }
        return maxRMS
    }

    private static func clonePCMBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frameLength = buffer.frameLength
        guard frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: frameLength) else {
            return nil
        }
        copy.frameLength = frameLength

        if let srcChannels = buffer.floatChannelData, let dstChannels = copy.floatChannelData {
            let channelCount = Int(buffer.format.channelCount)
            let byteCount = Int(frameLength) * MemoryLayout<Float>.size
            for ch in 0..<channelCount {
                memcpy(dstChannels[ch], srcChannels[ch], byteCount)
            }
            return copy
        }

        let srcList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard srcList.count == dstList.count else { return nil }

        for index in 0..<srcList.count {
            let byteCount = min(Int(srcList[index].mDataByteSize), Int(dstList[index].mDataByteSize))
            if let src = srcList[index].mData, let dst = dstList[index].mData, byteCount > 0 {
                memcpy(dst, src, byteCount)
                dstList[index].mDataByteSize = UInt32(byteCount)
            }
        }
        return copy
    }
}

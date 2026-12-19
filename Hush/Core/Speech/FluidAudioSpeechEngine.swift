import Accelerate
import CoreML
import FluidAudioShim
import Foundation
import os

/// On-device `SpeechEngine` backed by FluidAudio Parakeet models (ANE) and Silero VAD v6.2.1.
public actor FluidAudioSpeechEngine: SpeechEngine {
    private nonisolated let modelInfoLock = OSAllocatedUnfairLock(
        initialState: FluidAudioSpeechEngine.makeModelInfo(for: .defaultChoice)
    )

    public nonisolated var modelInfo: SpeechModelInfo {
        modelInfoLock.withLock { $0 }
    }

    public private(set) var state: SpeechEngineState = .unloaded
    public private(set) var loadedModelID: String?

    public static let expectedSampleRate: Double = 16_000
    public static let minimumSamples: Int = 4_800 // 0.3 s at 16 kHz
    public static let minimumRMS: Float = 0.0005
    public static let vadThreshold: Float = 0.28
    public static let vadFallbackMinimumSamples: Int = 6_400 // 0.4 s at 16 kHz
    public static let vadFallbackMinimumRMS: Float = 0.0012
    public static let vadChunkSamples: Int = 4_096 // 256 ms at 16 kHz
    public static let vadPaddingSamples: Int = 4_000 // 250 ms at 16 kHz
    public static let sileroVadBundleName = "silero-vad-unified-256ms-v6.2.1.mlmodelc"

    public struct SpeechGateDecision: Equatable, Sendable {
        public let sampleRange: Range<Int>?
        public let usedFallback: Bool

        public init(sampleRange: Range<Int>?, usedFallback: Bool) {
            self.sampleRange = sampleRange
            self.usedFallback = usedFallback
        }
    }

    private var asrManager: AsrManager?
    private var vadManager: VadManager?
    private var loadedModelVersion: AsrModelVersion = .ultra
    private var isTranscribingPartial = false
    private var partialCompletionWaiters: [CheckedContinuation<Void, Never>] = []
    private var transcriptionCompletionWaiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func loadModels(asrDirectory: URL, vadModelDirectory: URL) async throws {
        let inferredID = Self.inferModelID(from: asrDirectory)
        try await loadModels(asrDirectory: asrDirectory, vadModelDirectory: vadModelDirectory, modelID: inferredID)
    }

    /// Loads or switches the active FluidAudio ASR model without corrupting in-flight dictation.
    public func loadModels(asrDirectory: URL, vadModelDirectory: URL, modelID: String) async throws {
        // Wait for any in-flight dictation transcription or partial decode to finish before swapping models.
        while case .transcribing = state {
            await withCheckedContinuation { continuation in
                transcriptionCompletionWaiters.append(continuation)
            }
        }
        while isTranscribingPartial {
            await withCheckedContinuation { continuation in
                partialCompletionWaiters.append(continuation)
            }
        }

        if case .loading = state {
            throw SpeechEngineError.alreadyLoading
        }

        let previousAsr = asrManager
        let previousVad = vadManager
        let previousVersion = loadedModelVersion
        let previousModelID = loadedModelID
        let previousModelInfo = modelInfo
        let hadLoadedModel = (previousAsr != nil && previousVad != nil)

        state = .loading
        ModelHub.offlineMode = true

        do {
            let vadBundleURL = resolveVadBundleURL(from: vadModelDirectory)
            guard FileManager.default.fileExists(atPath: vadBundleURL.path) else {
                throw SpeechEngineError.modelFilesMissing(vadBundleURL.path)
            }
            guard FileManager.default.fileExists(atPath: asrDirectory.path) else {
                throw SpeechEngineError.modelFilesMissing(asrDirectory.path)
            }

            let targetVersion = Self.asrModelVersion(for: modelID)
            let targetChoice = ASRModelChoice.choice(for: modelID) ?? .defaultChoice
            let targetInfo = Self.makeModelInfo(for: targetChoice)

            let vadMLModel = try MLModel(contentsOf: vadBundleURL)
            let vadConfig = VadConfig(
                defaultThreshold: Self.vadThreshold,
                computeUnits: .cpuAndNeuralEngine
            )
            let loadedVadManager = VadManager(config: vadConfig, vadModel: vadMLModel)

            let asrModels = try AsrModels.loadLocal(from: asrDirectory, version: targetVersion)
            let loadedAsrManager = AsrManager(config: .default)
            try await loadedAsrManager.loadModels(asrModels)

            self.vadManager = loadedVadManager
            self.asrManager = loadedAsrManager
            self.loadedModelVersion = targetVersion
            self.loadedModelID = targetChoice.id
            self.modelInfoLock.withLock { $0 = targetInfo }
            self.state = .ready(targetInfo)

            if let previousAsr, previousAsr !== loadedAsrManager {
                await previousAsr.cleanup()
            }
        } catch let engineError as SpeechEngineError {
            if hadLoadedModel {
                self.asrManager = previousAsr
                self.vadManager = previousVad
                self.loadedModelVersion = previousVersion
                self.loadedModelID = previousModelID
                self.modelInfoLock.withLock { $0 = previousModelInfo }
                self.state = .ready(previousModelInfo)
            } else {
                self.state = .failed(engineError.localizedDescription)
            }
            throw engineError
        } catch {
            let message = error.localizedDescription
            if hadLoadedModel {
                self.asrManager = previousAsr
                self.vadManager = previousVad
                self.loadedModelVersion = previousVersion
                self.loadedModelID = previousModelID
                self.modelInfoLock.withLock { $0 = previousModelInfo }
                self.state = .ready(previousModelInfo)
            } else {
                self.state = .failed(message)
            }
            throw SpeechEngineError.modelLoadFailed(message)
        }
    }

    /// Convenience helper to load the currently selected model from `ModelManager`.
    public func loadSelectedModel(from modelManager: ModelManager) async throws {
        let (modelID, asrDir, vadDir, isInstalled) = await MainActor.run {
            let id = modelManager.selectedModelID
            let asr = modelManager.asrModelDirectory
            let vad = modelManager.vadModelDirectory
            let ok = modelManager.checkLocalAvailability()
            return (id, asr, vad, ok)
        }
        guard isInstalled else {
            throw SpeechEngineError.modelFilesMissing(asrDir.path)
        }
        try await loadModels(asrDirectory: asrDir, vadModelDirectory: vadDir, modelID: modelID)
    }

    /// Maps a catalog model ID to FluidAudio's `AsrModelVersion`.
    public nonisolated static func asrModelVersion(for modelID: String) -> AsrModelVersion {
        switch modelID {
        case ModelManifest.parakeetV2.id:
            return .v2
        case ModelManifest.parakeetV3.id:
            return .v3
        case ModelManifest.parakeetRedux.id:
            return .redux
        case ModelManifest.parakeetTdtCtc110m.id:
            return .tdtCtc110m
        default:
            return .ultra
        }
    }

    /// Infers a catalog model ID from an on-disk model directory path.
    public nonisolated static func inferModelID(from directory: URL) -> String {
        let path = directory.path
        for choice in ASRModelChoice.allChoices where path.contains(choice.id) {
            return choice.id
        }
        return ASRModelChoice.defaultChoice.id
    }

    private nonisolated static func makeModelInfo(for choice: ASRModelChoice) -> SpeechModelInfo {
        SpeechModelInfo(
            id: choice.id,
            displayName: choice.technicalName,
            version: "0.18.7",
            license: "CC-BY-4.0 (Parakeet) + MIT (Silero VAD)",
            languagesSummary: choice.languagesSummary,
            approximateSizeBytes: choice.sizeBytes
        )
    }

    public func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResult {
        if case .transcribing = state {
            throw SpeechEngineError.alreadyTranscribing
        }
        guard case .ready = state, let asrManager, let vadManager else {
            throw SpeechEngineError.notLoaded
        }

        guard abs(request.sampleRate - Self.expectedSampleRate) <= 1.0 else {
            throw SpeechEngineError.invalidAudioData(
                "Expected \(Int(Self.expectedSampleRate)) Hz sample rate, got \(request.sampleRate) Hz."
            )
        }

        let samples = request.samples
        let audioDuration = Double(samples.count) / Self.expectedSampleRate

        // Pre-ASR guard: discard accidental short taps (< 0.3 s) and digital silence.
        guard samples.count >= Self.minimumSamples else {
            return Self.emptyResult(audioDuration: audioDuration)
        }

        let rms = vDSP.rootMeanSquare(samples)
        guard rms >= Self.minimumRMS else {
            return Self.emptyResult(audioDuration: audioDuration)
        }

        state = .transcribing
        defer {
            if case .transcribing = state {
                state = .ready(modelInfo)
            }
            let waiters = transcriptionCompletionWaiters
            transcriptionCompletionWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }

        if isTranscribingPartial {
            await withCheckedContinuation { continuation in
                partialCompletionWaiters.append(continuation)
            }
        }

        guard let activeAsr = self.asrManager ?? asrManager as AsrManager?,
              let activeVad = self.vadManager ?? vadManager as VadManager?,
              case .transcribing = state else {
            throw SpeechEngineError.notLoaded
        }

        do {
            return try await runVadAndDecode(
                samples: samples,
                audioDuration: audioDuration,
                rms: rms,
                asrManager: activeAsr,
                vadManager: activeVad,
                checkCancellation: false
            )
        } catch let engineError as SpeechEngineError {
            throw engineError
        } catch {
            throw SpeechEngineError.transcriptionFailed(error.localizedDescription)
        }
    }

    /// Fast non-final decoding of the live growing PCM buffer without mutating engine state on busy/error paths.
    public func transcribePartial(_ request: TranscriptionRequest) async throws -> TranscriptionResult {
        let audioDuration = Double(request.samples.count) / Self.expectedSampleRate

        guard case .ready = state,
              !isTranscribingPartial,
              let asrManager,
              let vadManager,
              abs(request.sampleRate - Self.expectedSampleRate) <= 1.0 else {
            return Self.emptyResult(audioDuration: audioDuration)
        }

        let samples = request.samples
        guard samples.count >= Self.minimumSamples else {
            return Self.emptyResult(audioDuration: audioDuration)
        }

        let rms = vDSP.rootMeanSquare(samples)
        guard rms >= Self.minimumRMS else {
            return Self.emptyResult(audioDuration: audioDuration)
        }

        isTranscribingPartial = true
        defer {
            isTranscribingPartial = false
            let waiters = partialCompletionWaiters
            partialCompletionWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }

        do {
            return try await runVadAndDecode(
                samples: samples,
                audioDuration: audioDuration,
                rms: rms,
                asrManager: asrManager,
                vadManager: vadManager,
                checkCancellation: true
            )
        } catch {
            return Self.emptyResult(audioDuration: audioDuration)
        }
    }

    public func unload() async {
        await asrManager?.cleanup()
        asrManager = nil
        vadManager = nil
        loadedModelID = nil
        loadedModelVersion = .ultra
        state = .unloaded
        let waiters = transcriptionCompletionWaiters
        transcriptionCompletionWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// Pure VAD gating decision: uses Silero chunks `>= 0.28`, falling back to full-buffer decode
    /// when `samples.count >= 6_400` and `rms >= 0.0012` for quiet/Bluetooth speech.
    public nonisolated static func evaluateSpeechGate(
        sampleCount: Int,
        rms: Float,
        vadProbabilities: [(isVoiceActive: Bool, probability: Float)]
    ) -> SpeechGateDecision {
        let speechIndices = vadProbabilities.enumerated().compactMap { index, result -> Int? in
            (result.isVoiceActive || result.probability >= vadThreshold) ? index : nil
        }

        if let firstSpeechChunk = speechIndices.first,
           let lastSpeechChunk = speechIndices.last {
            let startSample = max(0, firstSpeechChunk * vadChunkSamples - vadPaddingSamples)
            let endSample = min(
                sampleCount,
                (lastSpeechChunk + 1) * vadChunkSamples + vadPaddingSamples
            )
            if endSample - startSample >= minimumSamples {
                return SpeechGateDecision(sampleRange: startSample..<endSample, usedFallback: false)
            }
        }

        if sampleCount >= vadFallbackMinimumSamples && rms >= vadFallbackMinimumRMS {
            return SpeechGateDecision(sampleRange: 0..<sampleCount, usedFallback: true)
        }

        return SpeechGateDecision(sampleRange: nil, usedFallback: false)
    }

    private func runVadAndDecode(
        samples: [Float],
        audioDuration: TimeInterval,
        rms: Float,
        asrManager: AsrManager,
        vadManager: VadManager,
        checkCancellation: Bool
    ) async throws -> TranscriptionResult {
        // Utterance-level Silero VAD gate: trim only leading/trailing silence with 250 ms padding.
        // Never split mid-utterance pauses so Parakeet preserves punctuation and capitalization context.
        let vadResults = try await vadManager.process(samples)
        if checkCancellation && Task.isCancelled {
            return Self.emptyResult(audioDuration: audioDuration)
        }

        let gateDecision = Self.evaluateSpeechGate(
            sampleCount: samples.count,
            rms: rms,
            vadProbabilities: vadResults.map { ($0.isVoiceActive, $0.probability) }
        )

        guard let sampleRange = gateDecision.sampleRange else {
            return Self.emptyResult(audioDuration: audioDuration)
        }

        let gatedSamples = Array(samples[sampleRange])
        let vadTrimmedDuration = Double(gatedSamples.count) / Self.expectedSampleRate

        var decoderState = TdtDecoderState.make(decoderLayers: loadedModelVersion.decoderLayers)
        let clock = ContinuousClock()
        let startInstant = clock.now
        let asrResult = try await asrManager.transcribe(gatedSamples, decoderState: &decoderState)
        let elapsed = startInstant.duration(to: clock.now)
        let inferenceDuration =
            Double(elapsed.components.seconds) +
            Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000.0

        let rtfx: Float = inferenceDuration > 0
            ? Float(vadTrimmedDuration / inferenceDuration)
            : asrResult.rtfx
        let hasText = !asrResult.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return TranscriptionResult(
            text: asrResult.text,
            audioDuration: audioDuration,
            inferenceDuration: inferenceDuration,
            rtfx: rtfx,
            vadTrimmedDuration: vadTrimmedDuration,
            speechDetected: hasText
        )
    }

    private nonisolated static func emptyResult(audioDuration: TimeInterval) -> TranscriptionResult {
        TranscriptionResult(
            text: "",
            audioDuration: audioDuration,
            inferenceDuration: 0,
            rtfx: 0,
            vadTrimmedDuration: 0,
            speechDetected: false
        )
    }

    private func resolveVadBundleURL(from directory: URL) -> URL {
        if directory.lastPathComponent == Self.sileroVadBundleName {
            return directory
        }
        return directory.appendingPathComponent(Self.sileroVadBundleName, isDirectory: true)
    }
}

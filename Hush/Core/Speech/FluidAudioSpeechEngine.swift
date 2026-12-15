import Accelerate
import CoreML
import FluidAudioShim
import Foundation

/// On-device `SpeechEngine` backed by FluidAudio Parakeet Ultra (ANE) and Silero VAD v6.2.1.
public actor FluidAudioSpeechEngine: SpeechEngine {
    public nonisolated let modelInfo = SpeechModelInfo(
        id: ModelManifest.parakeetUltra.id,
        displayName: "Parakeet Ultra",
        version: "0.18.7",
        license: "CC-BY-4.0 (Parakeet) + MIT (Silero VAD)",
        languagesSummary: "25 European languages (incl. English)",
        approximateSizeBytes: ModelManifest.parakeetUltra.totalSizeBytes
    )

    public private(set) var state: SpeechEngineState = .unloaded

    public static let expectedSampleRate: Double = 16_000
    public static let minimumSamples: Int = 4_800 // 0.3 s at 16 kHz
    public static let minimumRMS: Float = 0.002
    public static let vadThreshold: Float = 0.40
    public static let vadChunkSamples: Int = 4_096 // 256 ms at 16 kHz
    public static let vadPaddingSamples: Int = 4_000 // 250 ms at 16 kHz
    public static let sileroVadBundleName = "silero-vad-unified-256ms-v6.2.1.mlmodelc"

    private var asrManager: AsrManager?
    private var vadManager: VadManager?

    public init() {}

    public func loadModels(asrDirectory: URL, vadModelDirectory: URL) async throws {
        if case .loading = state {
            throw SpeechEngineError.alreadyLoading
        }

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

            let vadMLModel = try MLModel(contentsOf: vadBundleURL)
            let vadConfig = VadConfig(
                defaultThreshold: Self.vadThreshold,
                computeUnits: .cpuAndNeuralEngine
            )
            let loadedVadManager = VadManager(config: vadConfig, vadModel: vadMLModel)

            let asrModels = try AsrModels.loadLocal(from: asrDirectory, version: .ultra)
            let loadedAsrManager = AsrManager(config: .default)
            try await loadedAsrManager.loadModels(asrModels)

            self.vadManager = loadedVadManager
            self.asrManager = loadedAsrManager
            self.state = .ready(modelInfo)
        } catch let engineError as SpeechEngineError {
            self.state = .failed(engineError.localizedDescription)
            throw engineError
        } catch {
            let message = error.localizedDescription
            self.state = .failed(message)
            throw SpeechEngineError.modelLoadFailed(message)
        }
    }

    public func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResult {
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

        // Pre-ASR guard: discard accidental short taps (< 0.3 s) and digital silence (RMS < 0.002).
        guard samples.count >= Self.minimumSamples else {
            return TranscriptionResult(
                text: "",
                audioDuration: audioDuration,
                inferenceDuration: 0,
                rtfx: 0,
                vadTrimmedDuration: 0,
                speechDetected: false
            )
        }

        let rms = vDSP.rootMeanSquare(samples)
        guard rms >= Self.minimumRMS else {
            return TranscriptionResult(
                text: "",
                audioDuration: audioDuration,
                inferenceDuration: 0,
                rtfx: 0,
                vadTrimmedDuration: 0,
                speechDetected: false
            )
        }

        state = .transcribing
        defer {
            if case .transcribing = state {
                state = .ready(modelInfo)
            }
        }

        do {
            // Utterance-level Silero VAD gate: trim only leading/trailing silence with 250 ms padding.
            // Never split mid-utterance pauses so Parakeet preserves punctuation and capitalization context.
            let vadResults = try await vadManager.process(samples)
            let speechIndices = vadResults.enumerated().compactMap { index, result -> Int? in
                (result.isVoiceActive || result.probability >= Self.vadThreshold) ? index : nil
            }

            guard let firstSpeechChunk = speechIndices.first,
                  let lastSpeechChunk = speechIndices.last else {
                return TranscriptionResult(
                    text: "",
                    audioDuration: audioDuration,
                    inferenceDuration: 0,
                    rtfx: 0,
                    vadTrimmedDuration: 0,
                    speechDetected: false
                )
            }

            let startSample = max(0, firstSpeechChunk * Self.vadChunkSamples - Self.vadPaddingSamples)
            let endSample = min(
                samples.count,
                (lastSpeechChunk + 1) * Self.vadChunkSamples + Self.vadPaddingSamples
            )
            let gatedSamples = Array(samples[startSample..<endSample])
            let vadTrimmedDuration = Double(gatedSamples.count) / Self.expectedSampleRate

            guard gatedSamples.count >= Self.minimumSamples else {
                return TranscriptionResult(
                    text: "",
                    audioDuration: audioDuration,
                    inferenceDuration: 0,
                    rtfx: 0,
                    vadTrimmedDuration: 0,
                    speechDetected: false
                )
            }

            var decoderState = TdtDecoderState.make(decoderLayers: 2)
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

            return TranscriptionResult(
                text: asrResult.text,
                audioDuration: audioDuration,
                inferenceDuration: inferenceDuration,
                rtfx: rtfx,
                vadTrimmedDuration: vadTrimmedDuration,
                speechDetected: true
            )
        } catch let engineError as SpeechEngineError {
            throw engineError
        } catch {
            throw SpeechEngineError.transcriptionFailed(error.localizedDescription)
        }
    }

    public func unload() async {
        await asrManager?.cleanup()
        asrManager = nil
        vadManager = nil
        state = .unloaded
    }

    private func resolveVadBundleURL(from directory: URL) -> URL {
        if directory.lastPathComponent == Self.sileroVadBundleName {
            return directory
        }
        return directory.appendingPathComponent(Self.sileroVadBundleName, isDirectory: true)
    }
}

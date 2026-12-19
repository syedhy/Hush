import Foundation

/// Metadata describing an on-device speech recognition model.
public struct SpeechModelInfo: Sendable, Equatable, Hashable, Codable {
    public let id: String
    public let displayName: String
    public let version: String
    public let license: String
    public let languagesSummary: String
    public let approximateSizeBytes: Int64

    public init(
        id: String,
        displayName: String,
        version: String,
        license: String,
        languagesSummary: String,
        approximateSizeBytes: Int64
    ) {
        self.id = id
        self.displayName = displayName
        self.version = version
        self.license = license
        self.languagesSummary = languagesSummary
        self.approximateSizeBytes = approximateSizeBytes
    }
}

/// Lifecycle state of a `SpeechEngine` instance.
public enum SpeechEngineState: Sendable, Equatable {
    case unloaded
    case loading
    case ready(SpeechModelInfo)
    case transcribing
    case failed(String)
}

/// Input audio payload for an offline transcription pass.
public struct TranscriptionRequest: Sendable, Equatable {
    /// Mono 32-bit floating-point PCM samples normalized to `[-1.0, 1.0]`.
    public let samples: [Float]
    /// Sample rate in Hz (expected `16_000` Hz for Parakeet + Silero VAD).
    public let sampleRate: Double
    /// Optional BCP-47 language hint; `nil` enables automatic detection.
    public let languageCode: String?

    public init(
        samples: [Float],
        sampleRate: Double = 16_000,
        languageCode: String? = nil
    ) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.languageCode = languageCode
    }
}

/// Result of a single transcription pass, including timing and VAD telemetry.
public struct TranscriptionResult: Sendable, Equatable {
    public let text: String
    public let audioDuration: TimeInterval
    public let inferenceDuration: TimeInterval
    public let rtfx: Float
    public let vadTrimmedDuration: TimeInterval
    public let speechDetected: Bool

    public init(
        text: String,
        audioDuration: TimeInterval,
        inferenceDuration: TimeInterval,
        rtfx: Float,
        vadTrimmedDuration: TimeInterval,
        speechDetected: Bool
    ) {
        self.text = text
        self.audioDuration = audioDuration
        self.inferenceDuration = inferenceDuration
        self.rtfx = rtfx
        self.vadTrimmedDuration = vadTrimmedDuration
        self.speechDetected = speechDetected
    }
}

/// Errors thrown by `SpeechEngine` implementations.
public enum SpeechEngineError: Error, LocalizedError, Sendable, Equatable {
    case notLoaded
    case alreadyLoading
    case alreadyTranscribing
    case invalidAudioData(String)
    case modelFilesMissing(String)
    case modelLoadFailed(String)
    case transcriptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notLoaded:
            return "Speech models are not loaded."
        case .alreadyLoading:
            return "Speech models are already loading."
        case .alreadyTranscribing:
            return "A transcription is already in progress."
        case let .invalidAudioData(reason):
            return "Invalid audio data: \(reason)"
        case let .modelFilesMissing(details):
            return "Required speech model files are missing: \(details)"
        case let .modelLoadFailed(reason):
            return "Failed to load speech models: \(reason)"
        case let .transcriptionFailed(reason):
            return "Transcription failed: \(reason)"
        }
    }
}

/// Pure-Swift abstraction over the on-device speech recognition runtime.
///
/// Implementations encapsulate framework-specific model loading, VAD gating,
/// and inference so orchestration and UI layers remain runtime-agnostic.
public protocol SpeechEngine: Sendable {
    var state: SpeechEngineState { get async }
    var modelInfo: SpeechModelInfo { get }

    func loadModels(asrDirectory: URL, vadModelDirectory: URL) async throws
    func loadModels(asrDirectory: URL, vadModelDirectory: URL, modelID: String) async throws
    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResult
    func transcribePartial(_ request: TranscriptionRequest) async throws -> TranscriptionResult
    func unload() async
}

public extension SpeechEngine {
    func loadModels(asrDirectory: URL, vadModelDirectory: URL, modelID: String) async throws {
        try await loadModels(asrDirectory: asrDirectory, vadModelDirectory: vadModelDirectory)
    }

    func transcribePartial(_ request: TranscriptionRequest) async throws -> TranscriptionResult {
        try await transcribe(request)
    }
}

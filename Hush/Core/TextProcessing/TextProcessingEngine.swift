import Foundation

/// User-configurable options controlling post-transcription text cleanup.
public struct TextProcessingOptions: Equatable, Hashable, Sendable, Codable {
    public var isEnabled: Bool
    public var removeFillers: Bool
    public var normalizePunctuation: Bool
    public var capitalizeSentences: Bool
    public var useContextualAI: Bool
    public var targetAppName: String?
    public var isPartial: Bool
    public var vocabularyEntries: [VocabularyEntry]
    public var voiceCommandsEnabled: Bool
    public var appendTrailingSpace: Bool

    public init(
        isEnabled: Bool = true,
        removeFillers: Bool = true,
        normalizePunctuation: Bool = true,
        capitalizeSentences: Bool = true,
        useContextualAI: Bool = false,
        targetAppName: String? = nil,
        isPartial: Bool = false,
        vocabularyEntries: [VocabularyEntry] = [],
        voiceCommandsEnabled: Bool = false,
        appendTrailingSpace: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.removeFillers = removeFillers
        self.normalizePunctuation = normalizePunctuation
        self.capitalizeSentences = capitalizeSentences
        self.useContextualAI = useContextualAI
        self.targetAppName = targetAppName
        self.isPartial = isPartial
        self.vocabularyEntries = vocabularyEntries
        self.voiceCommandsEnabled = voiceCommandsEnabled
        self.appendTrailingSpace = appendTrailingSpace
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case removeFillers
        case normalizePunctuation
        case capitalizeSentences
        case useContextualAI
        case targetAppName
        case isPartial
        case vocabularyEntries
        case voiceCommandsEnabled
        case appendTrailingSpace
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        self.removeFillers = try container.decode(Bool.self, forKey: .removeFillers)
        self.normalizePunctuation = try container.decode(Bool.self, forKey: .normalizePunctuation)
        self.capitalizeSentences = try container.decode(Bool.self, forKey: .capitalizeSentences)
        self.useContextualAI = try container.decodeIfPresent(Bool.self, forKey: .useContextualAI) ?? false
        self.targetAppName = try container.decodeIfPresent(String.self, forKey: .targetAppName)
        self.isPartial = try container.decodeIfPresent(Bool.self, forKey: .isPartial) ?? false
        self.vocabularyEntries = try container.decodeIfPresent([VocabularyEntry].self, forKey: .vocabularyEntries) ?? []
        self.voiceCommandsEnabled = try container.decodeIfPresent(Bool.self, forKey: .voiceCommandsEnabled) ?? false
        self.appendTrailingSpace = try container.decodeIfPresent(Bool.self, forKey: .appendTrailingSpace) ?? false
    }

    /// Standard V1 cleanup profile with deterministic punctuation, capitalization, and safe filler removal enabled.
    public static let `default` = TextProcessingOptions(
        isEnabled: true,
        removeFillers: true,
        normalizePunctuation: true,
        capitalizeSentences: true,
        useContextualAI: false
    )

    /// Cleanup profile enabling on-device contextual AI correction on top of deterministic cleanup.
    public static let contextualDefault = TextProcessingOptions(
        isEnabled: true,
        removeFillers: true,
        normalizePunctuation: true,
        capitalizeSentences: true,
        useContextualAI: true
    )

    /// Pass-through profile that returns the raw transcript untouched.
    public static let raw = TextProcessingOptions(
        isEnabled: false,
        removeFillers: false,
        normalizePunctuation: false,
        capitalizeSentences: false,
        useContextualAI: false
    )
}

/// Output of a text-processing pass, including raw preservation and telemetry.
public struct TextProcessingResult: Equatable, Sendable {
    public let rawText: String
    public let processedText: String
    public let didApplyCleanup: Bool
    public let usedFallback: Bool
    public let removedFillerCount: Int
    public let didApplyContextualAI: Bool
    public let didScratch: Bool
    public let appliedVoiceCommands: [VoiceCommand]

    public init(
        rawText: String,
        processedText: String,
        didApplyCleanup: Bool,
        usedFallback: Bool = false,
        removedFillerCount: Int = 0,
        didApplyContextualAI: Bool = false,
        didScratch: Bool = false,
        appliedVoiceCommands: [VoiceCommand] = []
    ) {
        self.rawText = rawText
        self.processedText = processedText
        self.didApplyCleanup = didApplyCleanup
        self.usedFallback = usedFallback
        self.removedFillerCount = removedFillerCount
        self.didApplyContextualAI = didApplyContextualAI
        self.didScratch = didScratch
        self.appliedVoiceCommands = appliedVoiceCommands
    }
}

/// Errors thrown by text-processing engines before fallback is applied.
public enum TextProcessingError: LocalizedError, Equatable, Sendable {
    case emptyOutput
    case processingFailed(String)
    case modelUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .emptyOutput:
            return "Text processing produced an empty result."
        case let .processingFailed(reason):
            return "Text processing failed: \(reason)"
        case let .modelUnavailable(reason):
            return reason
        }
    }
}

/// Abstraction separating post-transcription text cleanup from speech recognition.
public protocol TextProcessingEngine: Sendable {
    func process(_ rawText: String, options: TextProcessingOptions) throws -> TextProcessingResult
    func processAsync(_ rawText: String, options: TextProcessingOptions) async -> TextProcessingResult
}

public extension TextProcessingEngine {
    /// Default asynchronous hook forwarding to synchronous `processWithFallback`.
    func processAsync(_ rawText: String, options: TextProcessingOptions) async -> TextProcessingResult {
        processWithFallback(rawText, options: options)
    }

    /// Runs `process(_:options:)` and always preserves `rawText` when cleanup throws or
    /// unexpectedly produces an empty string from non-whitespace input.
    func processWithFallback(_ rawText: String, options: TextProcessingOptions) -> TextProcessingResult {
        do {
            let result = try process(rawText, options: options)
            let intentionalEmptyCommand = result.didScratch || result.appliedVoiceCommands.contains(.scratchThat)
            if !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               result.processedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !intentionalEmptyCommand {
                return TextProcessingResult(
                    rawText: rawText,
                    processedText: rawText,
                    didApplyCleanup: false,
                    usedFallback: true,
                    removedFillerCount: 0,
                    didApplyContextualAI: false,
                    didScratch: false,
                    appliedVoiceCommands: result.appliedVoiceCommands
                )
            }
            return result
        } catch {
            return TextProcessingResult(
                rawText: rawText,
                processedText: rawText,
                didApplyCleanup: false,
                usedFallback: true,
                removedFillerCount: 0,
                didApplyContextualAI: false
            )
        }
    }
}

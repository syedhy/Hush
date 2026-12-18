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

    public init(
        isEnabled: Bool = true,
        removeFillers: Bool = true,
        normalizePunctuation: Bool = true,
        capitalizeSentences: Bool = true,
        useContextualAI: Bool = false,
        targetAppName: String? = nil,
        isPartial: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.removeFillers = removeFillers
        self.normalizePunctuation = normalizePunctuation
        self.capitalizeSentences = capitalizeSentences
        self.useContextualAI = useContextualAI
        self.targetAppName = targetAppName
        self.isPartial = isPartial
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

    public init(
        rawText: String,
        processedText: String,
        didApplyCleanup: Bool,
        usedFallback: Bool = false,
        removedFillerCount: Int = 0,
        didApplyContextualAI: Bool = false
    ) {
        self.rawText = rawText
        self.processedText = processedText
        self.didApplyCleanup = didApplyCleanup
        self.usedFallback = usedFallback
        self.removedFillerCount = removedFillerCount
        self.didApplyContextualAI = didApplyContextualAI
    }
}

/// Errors thrown by `TextProcessingEngine` implementations.
public enum TextProcessingError: Error, LocalizedError, Equatable, Sendable {
    case emptyOutput
    case processingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyOutput:
            return "Text processing produced empty output from non-empty input."
        case let .processingFailed(reason):
            return "Text processing failed: \(reason)"
        }
    }
}

/// Pure-Swift abstraction over post-transcription text cleanup.
public protocol TextProcessingEngine: Sendable {
    func process(_ rawText: String, options: TextProcessingOptions) throws -> TextProcessingResult
    func processAsync(_ rawText: String, options: TextProcessingOptions) async -> TextProcessingResult
}

public extension TextProcessingEngine {
    /// Default asynchronous entry point that delegates to `processWithFallback`.
    func processAsync(
        _ rawText: String,
        options: TextProcessingOptions = .default
    ) async -> TextProcessingResult {
        processWithFallback(rawText, options: options)
    }

    /// Runs `process(_:options:)` and guarantees raw-text preservation (`usedFallback == true`)
    /// if processing throws or yields empty/whitespace-only text from non-whitespace input.
    func processWithFallback(
        _ rawText: String,
        options: TextProcessingOptions = .default
    ) -> TextProcessingResult {
        let hasNonWhitespaceInput = !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        do {
            let result = try process(rawText, options: options)
            if hasNonWhitespaceInput && result.processedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return TextProcessingResult(
                    rawText: rawText,
                    processedText: rawText,
                    didApplyCleanup: false,
                    usedFallback: true,
                    removedFillerCount: 0
                )
            }
            return result
        } catch {
            return TextProcessingResult(
                rawText: rawText,
                processedText: rawText,
                didApplyCleanup: false,
                usedFallback: true,
                removedFillerCount: 0
            )
        }
    }
}

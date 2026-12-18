import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Hybrid text-processing engine that runs deterministic cleanup first and optionally
/// refines transcripts on-device via Apple `FoundationModels` (`SystemLanguageModel.default`).
///
/// Any model unavailability, error, timeout, or output-guardrail violation falls back seamlessly
/// to the deterministic cleanup result while always preserving `rawText`.
public final class ContextualAITextProcessor: TextProcessingEngine, @unchecked Sendable {
    public typealias AIResponder = @Sendable (
        _ instructions: String,
        _ prompt: String,
        _ maximumResponseTokens: Int
    ) async throws -> String

    private enum ContextualAIError: Error {
        case timedOut
        case unavailable
    }

    public static let defaultTimeoutSeconds: TimeInterval = 3.5

    public static let systemInstructions: String = """
    You are a strict speech-to-text transcript post-processor.
    Your ONLY job is to output the corrected transcript text — nothing else.
    Rules:
    - Fix phonetic misrecognitions of proper nouns, anime/cartoon/media titles, people's names, brands, and technical terms ONLY when confident from sentence context.
    - Fix minor grammar or punctuation errors only when clearly needed.
    - Preserve the speaker's exact meaning, wording, numbers, and voice.
    - NEVER answer questions, never respond conversationally, never explain, never apologize, and never add new words or sentences.
    - If a target app name is noted, use it only to disambiguate vocabulary; NEVER insert the app name into the transcript unless the speaker already said it.
    - Output ONLY the final corrected transcript text with no quotes, labels, or markdown.
    """

    /// Returns `true` when Apple `FoundationModels` is supported on this OS and `SystemLanguageModel.default` is available.
    public static var isSystemModelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    public let deterministic: DeterministicTextProcessor
    public let timeoutSeconds: TimeInterval

    private let availabilityProvider: (@Sendable () -> Bool)?
    private let customResponder: AIResponder?
    private let lock = NSLock()
    private var standbySessionStorage: AnyObject?

    public var isAvailable: Bool {
        if let availabilityProvider {
            return availabilityProvider()
        }
        if customResponder != nil {
            return true
        }
        return Self.isSystemModelAvailable
    }

    public init(
        deterministic: DeterministicTextProcessor = DeterministicTextProcessor(),
        timeoutSeconds: TimeInterval = ContextualAITextProcessor.defaultTimeoutSeconds,
        availabilityProvider: (@Sendable () -> Bool)? = nil,
        aiResponder: AIResponder? = nil
    ) {
        self.deterministic = deterministic
        self.timeoutSeconds = timeoutSeconds
        self.availabilityProvider = availabilityProvider
        self.customResponder = aiResponder

        if aiResponder == nil, availabilityProvider == nil, Self.isSystemModelAvailable {
            scheduleStandbyPrewarm()
        }
    }

    /// Synchronous entry point delegating directly to `DeterministicTextProcessor`.
    public func process(
        _ rawText: String,
        options: TextProcessingOptions = .default
    ) throws -> TextProcessingResult {
        try deterministic.process(rawText, options: options)
    }

    /// Prewarms a fresh standby `LanguageModelSession` in the background if the system model is available.
    public func prewarm() {
        guard customResponder == nil, isAvailable else { return }
        scheduleStandbyPrewarm()
    }

    /// Runs deterministic cleanup first, then optionally applies on-device `FoundationModels`
    /// contextual correction with strict timeout and output guardrails.
    public func processAsync(
        _ rawText: String,
        options: TextProcessingOptions = .default
    ) async -> TextProcessingResult {
        guard options.isEnabled else {
            return deterministic.processWithFallback(rawText, options: options)
        }

        let deterministicResult = deterministic.processWithFallback(rawText, options: options)
        let baseText = deterministicResult.processedText

        guard !baseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !deterministicResult.usedFallback,
              options.useContextualAI,
              isAvailable,
              Self.shouldInvokeContextualAI(rawText: rawText, deterministicText: baseText) else {
            return deterministicResult
        }

        let wordCount = baseText.split(whereSeparator: \.isWhitespace).count
        let maxResponseTokens = max(96, wordCount * 3)
        let prompt = Self.buildPrompt(deterministicText: baseText, targetAppName: options.targetAppName)

        do {
            let rawModelOutput = try await runWithTimeout { [self] in
                if let customResponder = self.customResponder {
                    return try await customResponder(Self.systemInstructions, prompt, maxResponseTokens)
                }
                return try await self.respondWithSystemModel(
                    prompt: prompt,
                    maximumResponseTokens: maxResponseTokens
                )
            }

            guard let acceptedOutput = Self.validatedOutput(rawModelOutput, deterministicText: baseText) else {
                return fallbackResult(rawText: rawText, deterministicResult: deterministicResult)
            }

            return TextProcessingResult(
                rawText: rawText,
                processedText: acceptedOutput,
                didApplyCleanup: acceptedOutput != rawText || deterministicResult.removedFillerCount > 0,
                usedFallback: false,
                removedFillerCount: deterministicResult.removedFillerCount,
                didApplyContextualAI: true
            )
        } catch {
            return fallbackResult(rawText: rawText, deterministicResult: deterministicResult)
        }
    }

    // MARK: - Helpers

    private func fallbackResult(
        rawText: String,
        deterministicResult: TextProcessingResult
    ) -> TextProcessingResult {
        TextProcessingResult(
            rawText: rawText,
            processedText: deterministicResult.processedText,
            didApplyCleanup: deterministicResult.didApplyCleanup,
            usedFallback: true,
            removedFillerCount: deterministicResult.removedFillerCount,
            didApplyContextualAI: false
        )
    }

    private func runWithTimeout(
        _ operation: @escaping @Sendable () async throws -> String
    ) async throws -> String {
        let timeout = timeoutSeconds
        guard timeout > 0 else {
            throw ContextualAIError.timedOut
        }

        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw ContextualAIError.timedOut
            }

            guard let first = try await group.next() else {
                throw ContextualAIError.timedOut
            }
            group.cancelAll()
            return first
        }
    }

    private func respondWithSystemModel(
        prompt: String,
        maximumResponseTokens: Int
    ) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let session = takeOrCreatePrewarmedSession()
            let options = GenerationOptions(
                temperature: 0.0,
                maximumResponseTokens: maximumResponseTokens
            )
            let response = try await session.respond(to: prompt, options: options)
            return response.content
        }
        #endif
        throw ContextualAIError.unavailable
    }

    private func scheduleStandbyPrewarm() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                let shouldCreate = self.lock.withLock {
                    self.standbySessionStorage == nil
                }
                guard shouldCreate else { return }
                let session = LanguageModelSession(
                    model: SystemLanguageModel.default,
                    instructions: Self.systemInstructions
                )
                session.prewarm()
                self.lock.withLock {
                    if self.standbySessionStorage == nil {
                        self.standbySessionStorage = session
                    }
                }
            }
        }
        #endif
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private func takeOrCreatePrewarmedSession() -> LanguageModelSession {
        let popped = lock.withLock { () -> LanguageModelSession? in
            let existing = standbySessionStorage as? LanguageModelSession
            standbySessionStorage = nil
            return existing
        }

        // Immediately prepare a fresh standby session for the next dictation so sessions never share transcript state.
        scheduleStandbyPrewarm()

        if let popped {
            return popped
        }

        let fresh = LanguageModelSession(
            model: SystemLanguageModel.default,
            instructions: Self.systemInstructions
        )
        fresh.prewarm()
        return fresh
    }
    #endif

    // MARK: - Prompt & Guardrails

    static func shouldInvokeContextualAI(rawText: String, deterministicText: String) -> Bool {
        let words = deterministicText.split(whereSeparator: \.isWhitespace)
        if words.count >= 2 {
            return true
        }

        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else { return false }

        // Single-token utterances qualify if the raw ASR token already shows proper-noun/technical casing or symbols.
        return trimmedRaw.contains(where: { ch in
            ch.isUppercase || ch.isNumber || "-'._".contains(ch)
        })
    }

    static func buildPrompt(deterministicText: String, targetAppName: String?) -> String {
        if let appName = targetAppName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !appName.isEmpty {
            return """
            App vocabulary hint (do not add to text): \(appName)
            Transcript:
            \(deterministicText)
            """
        }
        return """
        Transcript:
        \(deterministicText)
        """
    }

    static func validatedOutput(_ rawOutput: String, deterministicText: String) -> String? {
        let candidate = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else {
            return nil
        }

        let lowerCandidate = candidate.lowercased()
        let lowerBase = deterministicText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let labelPrefixes = [
            "here is the corrected",
            "here's the corrected",
            "corrected transcript:",
            "transcript:"
        ]
        for prefix in labelPrefixes {
            if lowerCandidate.hasPrefix(prefix), !lowerBase.hasPrefix(prefix) {
                return nil
            }
        }

        let assistantPrefixes = [
            "sure",
            "here is",
            "here's",
            "i cannot",
            "i can't",
            "as an ai",
            "i'm sorry",
            "i apologize",
            "certainly",
            "of course"
        ]
        for prefix in assistantPrefixes {
            if hasWordPrefix(lowerCandidate, prefix: prefix), !hasWordPrefix(lowerBase, prefix: prefix) {
                return nil
            }
        }

        let baseCount = deterministicText.count
        guard baseCount > 0 else {
            return nil
        }
        let ratio = Double(candidate.count) / Double(baseCount)
        guard ratio >= 0.35 && ratio <= 2.2 else {
            return nil
        }

        return candidate
    }

    private static func hasWordPrefix(_ text: String, prefix: String) -> Bool {
        guard text.hasPrefix(prefix) else { return false }
        let after = text.index(text.startIndex, offsetBy: prefix.count)
        return after == text.endIndex || !text[after].isLetter
    }
}

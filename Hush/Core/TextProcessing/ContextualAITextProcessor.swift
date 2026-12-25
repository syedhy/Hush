import Foundation
import os
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Hybrid text-processing engine that runs deterministic cleanup first and optionally
/// refines transcripts on-device via Apple `FoundationModels` (`SystemLanguageModel.default`).
///
/// Any model unavailability, error, timeout, or output-guardrail violation during dictation
/// falls back seamlessly to the deterministic cleanup result while always preserving `rawText`.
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
    Output ONLY the corrected transcript text — nothing else.
    Rules:
    - Fix phonetic misrecognitions (merged or split syllables, homophones) of proper nouns, people, companies, pop-culture/anime/cartoon/show/game titles, and technical terms (e.g. Xcode, SwiftUI, PostgreSQL, Kubernetes, TypeScript, GitHub) when confident from context.
    - When Vocab hints are provided, use the exact hint spelling if the transcript contains that term or a phonetic misspelling of it. Never insert an unrelated hint.
    - Fix minor grammar or punctuation errors only when clearly needed.
    - Preserve exact meaning, wording, numbers, and line breaks.
    - NEVER answer questions, converse, explain, apologize, or add new words or sentences.
    - Use an App hint only to disambiguate vocabulary; NEVER insert the app name unless spoken.
    - No quotes, labels, or markdown.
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
        prewarmOnInit: Bool = false,
        aiResponder: AIResponder? = nil
    ) {
        self.deterministic = deterministic
        self.timeoutSeconds = timeoutSeconds
        self.availabilityProvider = availabilityProvider
        self.customResponder = aiResponder

        if prewarmOnInit, aiResponder == nil, availabilityProvider == nil, Self.isSystemModelAvailable {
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
    /// contextual correction with custom vocabulary hints, strict timeout, and output guardrails.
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
              isAvailable else {
            return deterministicResult
        }

        let vocabularyHints = VocabularyStore.relevantHints(
            for: baseText,
            in: options.vocabularyEntries,
            maxCount: 12
        )

        guard Self.shouldInvokeContextualAI(
            rawText: rawText,
            deterministicText: baseText,
            vocabularyHints: vocabularyHints
        ) else {
            return deterministicResult
        }

        let wordCount = baseText.split(whereSeparator: \.isWhitespace).count
        let maxResponseTokens = max(96, wordCount * 3)
        let prompt = Self.buildPrompt(
            deterministicText: baseText,
            targetAppName: options.targetAppName,
            vocabularyHints: vocabularyHints
        )

        do {
            let rawModelOutput = try await runWithTimeout(seconds: timeoutSeconds) { [self] in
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
                didApplyCleanup: acceptedOutput != rawText || deterministicResult.removedFillerCount > 0 || !deterministicResult.appliedVoiceCommands.isEmpty,
                usedFallback: false,
                removedFillerCount: deterministicResult.removedFillerCount,
                didApplyContextualAI: true,
                didScratch: deterministicResult.didScratch,
                appliedVoiceCommands: deterministicResult.appliedVoiceCommands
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
            didApplyContextualAI: false,
            didScratch: deterministicResult.didScratch,
            appliedVoiceCommands: deterministicResult.appliedVoiceCommands
        )
    }

    private func runWithTimeout(
        seconds timeout: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> String
    ) async throws -> String {
        guard timeout > 0 else {
            throw ContextualAIError.timedOut
        }

        struct TimeoutRaceState: Sendable {
            var didResume: Bool = false
            var cancelledBeforeStart: Bool = false
            var workerTask: Task<Void, Never>? = nil
            var timerTask: Task<Void, Never>? = nil
            var continuation: CheckedContinuation<String, Error>? = nil
        }
        let raceState = OSAllocatedUnfairLock(initialState: TimeoutRaceState())

        @Sendable func finish(_ result: Result<String, Error>) {
            let (cont, worker, timer) = raceState.withLock { state -> (CheckedContinuation<String, Error>?, Task<Void, Never>?, Task<Void, Never>?) in
                let w = state.workerTask
                let t = state.timerTask
                state.workerTask = nil
                state.timerTask = nil
                if state.didResume {
                    return (nil, w, t)
                }
                state.didResume = true
                let c = state.continuation
                state.continuation = nil
                return (c, w, t)
            }
            worker?.cancel()
            timer?.cancel()
            cont?.resume(with: result)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelImmediately = raceState.withLock { state -> Bool in
                    if state.cancelledBeforeStart || state.didResume {
                        state.didResume = true
                        return true
                    }
                    state.continuation = continuation
                    return false
                }
                if cancelImmediately {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                let workerTask = Task.detached(priority: .userInitiated) {
                    do {
                        let output = try await operation()
                        finish(.success(output))
                    } catch {
                        finish(.failure(error))
                    }
                }

                let timerTask = Task.detached(priority: .userInitiated) {
                    do {
                        try await Task.sleep(for: .seconds(timeout))
                    } catch {
                        return
                    }
                    finish(.failure(ContextualAIError.timedOut))
                }

                let shouldCancelTasks = raceState.withLock { state -> Bool in
                    if state.didResume || state.cancelledBeforeStart {
                        return true
                    }
                    state.workerTask = workerTask
                    state.timerTask = timerTask
                    return false
                }
                if shouldCancelTasks {
                    workerTask.cancel()
                    timerTask.cancel()
                }
            }
        } onCancel: {
            raceState.withLock { state in
                state.cancelledBeforeStart = true
            }
            finish(.failure(CancellationError()))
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

    static func shouldInvokeContextualAI(
        rawText: String,
        deterministicText: String,
        vocabularyHints: [VocabularyEntry] = []
    ) -> Bool {
        if !vocabularyHints.isEmpty {
            return true
        }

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

    static func buildPrompt(
        deterministicText: String,
        targetAppName: String?,
        vocabularyHints: [VocabularyEntry] = []
    ) -> String {
        var lines: [String] = []
        if let appName = targetAppName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !appName.isEmpty {
            lines.append("App vocabulary hint (do not add to text): \(appName)")
        }

        let uniqueHints = deduplicatedHintTerms(from: vocabularyHints)
        if !uniqueHints.isEmpty {
            lines.append("Vocab: \(uniqueHints.joined(separator: ", "))")
        }

        lines.append("Transcript:")
        lines.append(deterministicText)
        return lines.joined(separator: "\n")
    }

    private static func deduplicatedHintTerms(from entries: [VocabularyEntry]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for entry in entries where entry.isEnabled && entry.kind == .spelling {
            let term = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            let key = term.lowercased()
            if seen.insert(key).inserted {
                result.append(term)
            }
        }
        return result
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
            "here is the updated",
            "here's the updated",
            "corrected transcript:",
            "transcript:",
            "output:",
            "result:"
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

        // Guard against spontaneous multi-paragraph hallucinations/explanations.
        let baseHasBlankLine = deterministicText.contains("\n\n")
        if !baseHasBlankLine && candidate.contains("\n\n") {
            return nil
        }

        let baseLineCount = deterministicText.split(separator: "\n", omittingEmptySubsequences: true).count
        let candidateLineCount = candidate.split(separator: "\n", omittingEmptySubsequences: true).count
        if (baseLineCount == 1 && candidateLineCount >= 2) || candidateLineCount > baseLineCount + 1 {
            return nil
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

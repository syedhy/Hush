import Foundation
import XCTest
@testable import Hush

private struct ThrowingMockTextProcessor: TextProcessingEngine {
    let error: TextProcessingError

    func process(_ rawText: String, options: TextProcessingOptions) throws -> TextProcessingResult {
        throw error
    }
}

private struct EmptyOutputMockTextProcessor: TextProcessingEngine {
    let output: String

    func process(_ rawText: String, options: TextProcessingOptions) throws -> TextProcessingResult {
        TextProcessingResult(
            rawText: rawText,
            processedText: output,
            didApplyCleanup: true,
            usedFallback: false,
            removedFillerCount: 0
        )
    }
}

final class TextProcessingTests: XCTestCase {
    private let processor = DeterministicTextProcessor()

    // MARK: - Options & No-Cleanup Mode

    func testOptionsPresets() {
        XCTAssertEqual(
            TextProcessingOptions.default,
            TextProcessingOptions(
                isEnabled: true,
                removeFillers: true,
                normalizePunctuation: true,
                capitalizeSentences: true
            )
        )
        XCTAssertEqual(
            TextProcessingOptions.raw,
            TextProcessingOptions(
                isEnabled: false,
                removeFillers: false,
                normalizePunctuation: false,
                capitalizeSentences: false
            )
        )
    }

    func testRawModeReturnsInputUntouched() throws {
        let raw = "  um , <unk>▁hello   world \t\n "
        let result = try processor.process(raw, options: .raw)

        XCTAssertEqual(result.rawText, raw)
        XCTAssertEqual(result.processedText, raw)
        XCTAssertFalse(result.didApplyCleanup)
        XCTAssertFalse(result.usedFallback)
        XCTAssertEqual(result.removedFillerCount, 0)
    }

    func testDisabledFlagOverridesIndividualCleanupToggles() throws {
        let options = TextProcessingOptions(
            isEnabled: false,
            removeFillers: true,
            normalizePunctuation: true,
            capitalizeSentences: true
        )
        let raw = "  uh ,  hello  "
        let result = try processor.process(raw, options: options)

        XCTAssertEqual(result.processedText, raw)
        XCTAssertFalse(result.didApplyCleanup)
        XCTAssertEqual(result.removedFillerCount, 0)
    }

    // MARK: - Empty & Whitespace Inputs

    func testEmptyAndWhitespaceOnlyInputs() throws {
        let emptyResult = try processor.process("", options: .default)
        XCTAssertEqual(emptyResult.processedText, "")
        XCTAssertFalse(emptyResult.didApplyCleanup)
        XCTAssertFalse(emptyResult.usedFallback)

        let whitespaceOnly = "  \t \n\n \r\n  "
        let whitespaceResult = try processor.process(whitespaceOnly, options: .default)
        XCTAssertEqual(whitespaceResult.processedText, "")
        XCTAssertTrue(whitespaceResult.didApplyCleanup)
        XCTAssertFalse(whitespaceResult.usedFallback)

        let fallbackWhitespace = processor.processWithFallback(whitespaceOnly, options: .default)
        XCTAssertEqual(fallbackWhitespace.processedText, "")
        XCTAssertFalse(fallbackWhitespace.usedFallback)
    }

    // MARK: - Whitespace & Artifact Cleanup

    func testStripsSentencePieceAndControlArtifactsPreservingLineBreaks() throws {
        let raw = "▁hello\u{0007}  <unk>  \tworld\r\n\r\n  ▁second   line\u{FFFD}  "
        let result = try processor.process(raw, options: .default)

        XCTAssertEqual(result.processedText, "Hello world\n\nSecond line.")
        XCTAssertTrue(result.didApplyCleanup)
        XCTAssertFalse(result.usedFallback)
    }

    func testCollapsesExcessiveBlankLinesAndSpaces() throws {
        let raw = "   first   sentence.   \n\n\n\n   second   sentence   "
        let result = try processor.process(raw, options: .default)

        XCTAssertEqual(result.processedText, "First sentence.\n\nSecond sentence.")
    }

    // MARK: - Punctuation Spacing & Trailing Period

    func testNormalizesSpaceBeforeAndAfterSentencePunctuation() throws {
        let raw = "hello , world ! how are you ? fine ; thanks : yes . done.Now"
        let result = try processor.process(raw, options: .default)

        XCTAssertEqual(result.processedText, "Hello, world! How are you? Fine; thanks: yes. Done. Now.")
    }

    func testAppendsTrailingPeriodOnMultiWordProseWithoutTerminalPunctuation() throws {
        let result = try processor.process("this is a quick test", options: .default)
        XCTAssertEqual(result.processedText, "This is a quick test.")
    }

    func testDoesNotAppendPeriodOnSingleWordOrAlreadyTerminatedUtterance() throws {
        let singleWord = try processor.process("hello", options: .default)
        XCTAssertEqual(singleWord.processedText, "Hello")

        let question = try processor.process("is this working?", options: .default)
        XCTAssertEqual(question.processedText, "Is this working?")

        let exclamation = try processor.process("great job!", options: .default)
        XCTAssertEqual(exclamation.processedText, "Great job!")

        let ellipsis = try processor.process("wait a second...", options: .default)
        XCTAssertEqual(ellipsis.processedText, "Wait a second...")
    }

    func testRespectsNormalizePunctuationDisabled() throws {
        let options = TextProcessingOptions(
            isEnabled: true,
            removeFillers: false,
            normalizePunctuation: false,
            capitalizeSentences: true
        )
        let result = try processor.process("hello , world", options: options)
        XCTAssertEqual(result.processedText, "Hello , world")
    }

    // MARK: - Sentence Capitalization

    func testCapitalizesOrdinaryLowercaseSentenceStartsOnly() throws {
        let raw = "hello there. how are things? iOS and macOS work well. iPhone and eBay too."
        let result = try processor.process(raw, options: .default)

        XCTAssertEqual(
            result.processedText,
            "Hello there. How are things? iOS and macOS work well. iPhone and eBay too."
        )
    }

    func testDoesNotAlterMixedCaseOrAllCapsOrCodeAtSentenceStart() throws {
        let cases: [(String, String)] = [
            ("iOS is fast.", "iOS is fast."),
            ("macOS runs locally.", "macOS runs locally."),
            ("iPhone syncs later.", "iPhone syncs later."),
            ("camelCase stays intact.", "camelCase stays intact."),
            ("eBay listing updated.", "eBay listing updated."),
            ("API and ANE work together.", "API and ANE work together."),
            ("kVK_Space is the hotkey.", "kVK_Space is the hotkey."),
            ("foo_bar returns true.", "foo_bar returns true."),
            ("v1.2.3 was released.", "v1.2.3 was released."),
            ("example.com is reachable.", "example.com is reachable."),
            ("/usr/local/bin has tools.", "/usr/local/bin has tools.")
        ]

        for (input, expected) in cases {
            let result = try processor.process(input, options: .default)
            XCTAssertEqual(result.processedText, expected, "Failed for input: \(input)")
        }
    }

    func testDoesNotCapitalizeAfterCommonAbbreviations() throws {
        let raw = "check e.g. this example and i.e. that case."
        let result = try processor.process(raw, options: .default)

        XCTAssertEqual(result.processedText, "Check e.g. this example and i.e. that case.")
    }

    func testRespectsCapitalizeSentencesDisabled() throws {
        let options = TextProcessingOptions(
            isEnabled: true,
            removeFillers: false,
            normalizePunctuation: true,
            capitalizeSentences: false
        )
        let result = try processor.process("hello world. second sentence", options: options)
        XCTAssertEqual(result.processedText, "hello world. second sentence.")
    }

    // MARK: - Preservation of Technical Terms, Names & Numbers

    func testPreservesTechnicalTokensWithoutBreakingPunctuationOrAppendingPeriod() throws {
        let cases: [(String, String)] = [
            ("pi is 3.14", "Pi is 3.14"),
            ("upgrade to v1.2.3", "Upgrade to v1.2.3"),
            ("connect to localhost:8080", "Connect to localhost:8080"),
            ("meet at 12:30", "Meet at 12:30"),
            ("visit example.com", "Visit example.com"),
            ("open https://example.com/docs?q=1&v=2", "Open https://example.com/docs?q=1&v=2"),
            ("open /usr/local/bin", "Open /usr/local/bin"),
            ("edit .env", "Edit .env"),
            ("written in C++", "Written in C++"),
            ("built with Node.js", "Built with Node.js"),
            ("built with SwiftUI", "Built with SwiftUI"),
            ("use CGEventTap", "Use CGEventTap"),
            ("bind kVK_Space", "Bind kVK_Space"),
            ("call foo_bar", "Call foo_bar"),
            ("total is 1,000,000", "Total is 1,000,000.")
        ]

        for (input, expected) in cases {
            let result = try processor.process(input, options: .default)
            XCTAssertEqual(result.processedText, expected, "Failed for technical input: \(input)")
        }
    }

    func testPreservesNamesAndNumbersAndValidAcronyms() throws {
        let raw = "um, Umar, Erma, and Ahmed met at 12:30 in the ER with 5 mm bolts."
        let result = try processor.process(raw, options: .default)

        XCTAssertEqual(
            result.processedText,
            "Umar, Erma, and Ahmed met at 12:30 in the ER with 5 mm bolts."
        )
        XCTAssertEqual(result.removedFillerCount, 1)
    }

    // MARK: - Filler & False-Start Removal

    func testRemovesAllSupportedStandaloneFillersCleanly() throws {
        let raw = "Um, uh, er, erm, ah, uhm, mm, hmm, let's ship this."
        let result = try processor.process(raw, options: .default)

        XCTAssertEqual(result.processedText, "Let's ship this.")
        XCTAssertEqual(result.removedFillerCount, 8)
    }

    func testRemovesMidSentenceAndTrailingFillersFixingCommasAndCapitalization() throws {
        let midWithCommas = try processor.process("I think, um, that it works.", options: .default)
        XCTAssertEqual(midWithCommas.processedText, "I think, that it works.")
        XCTAssertEqual(midWithCommas.removedFillerCount, 1)

        let midWithoutCommas = try processor.process("we should uh check the logs", options: .default)
        XCTAssertEqual(midWithoutCommas.processedText, "We should check the logs.")
        XCTAssertEqual(midWithoutCommas.removedFillerCount, 1)

        let trailingFiller = try processor.process("sounds good, um.", options: .default)
        XCTAssertEqual(trailingFiller.processedText, "Sounds good.")
        XCTAssertEqual(trailingFiller.removedFillerCount, 1)

        let nextSentenceFiller = try processor.process("First done. Um, second starts.", options: .default)
        XCTAssertEqual(nextSentenceFiller.processedText, "First done. Second starts.")
        XCTAssertEqual(nextSentenceFiller.removedFillerCount, 1)
    }

    func testRemovesImmediateCommaAndSpaceSeparatedStutters() throws {
        let commaStutter = try processor.process("I, I think the, the file works.", options: .default)
        XCTAssertEqual(commaStutter.processedText, "I think the file works.")
        XCTAssertEqual(commaStutter.removedFillerCount, 2)

        let combined = try processor.process("The, um, the a a test and, and it works.", options: .default)
        XCTAssertEqual(combined.processedText, "The a test and it works.")
        XCTAssertEqual(combined.removedFillerCount, 4)
    }

    func testDoesNotRemoveValidRepeatedWordsOutsideSafeStutterSet() throws {
        let raw = "I know that that works and he had had enough."
        let result = try processor.process(raw, options: .default)

        XCTAssertEqual(result.processedText, raw)
        XCTAssertEqual(result.removedFillerCount, 0)
    }

    func testRespectsRemoveFillersDisabled() throws {
        let options = TextProcessingOptions(
            isEnabled: true,
            removeFillers: false,
            normalizePunctuation: true,
            capitalizeSentences: true
        )
        let result = try processor.process("um, the the test", options: options)
        XCTAssertEqual(result.processedText, "Um, the the test.")
        XCTAssertEqual(result.removedFillerCount, 0)
    }

    // MARK: - Fallback Safety

    func testProcessWithFallbackPreservesRawTextWhenEngineThrows() {
        let mock = ThrowingMockTextProcessor(error: .processingFailed("simulated error"))
        let raw = "raw transcript text"
        let result = mock.processWithFallback(raw, options: .default)

        XCTAssertEqual(result.rawText, raw)
        XCTAssertEqual(result.processedText, raw)
        XCTAssertFalse(result.didApplyCleanup)
        XCTAssertTrue(result.usedFallback)
        XCTAssertEqual(result.removedFillerCount, 0)
    }

    func testProcessWithFallbackPreservesRawTextWhenEngineProducesEmptyOrWhitespaceOutput() {
        let raw = "important dictated phrase"

        let emptyMock = EmptyOutputMockTextProcessor(output: "")
        let emptyResult = emptyMock.processWithFallback(raw, options: .default)
        XCTAssertEqual(emptyResult.processedText, raw)
        XCTAssertFalse(emptyResult.didApplyCleanup)
        XCTAssertTrue(emptyResult.usedFallback)

        let whitespaceMock = EmptyOutputMockTextProcessor(output: "   \n\t ")
        let whitespaceResult = whitespaceMock.processWithFallback(raw, options: .default)
        XCTAssertEqual(whitespaceResult.processedText, raw)
        XCTAssertFalse(whitespaceResult.didApplyCleanup)
        XCTAssertTrue(whitespaceResult.usedFallback)
    }

    func testProcessWithFallbackPreservesFillerOnlyNonWhitespaceInput() {
        let result = processor.processWithFallback("um", options: .default)
        XCTAssertEqual(result.rawText, "um")
        XCTAssertEqual(result.processedText, "um")
        XCTAssertFalse(result.didApplyCleanup)
        XCTAssertTrue(result.usedFallback)
        XCTAssertFalse(result.didApplyContextualAI)
    }

    // MARK: - Contextual AI Text Processing

    func testContextualDefaultPresetAndSynchronousDelegation() throws {
        XCTAssertEqual(
            TextProcessingOptions.contextualDefault,
            TextProcessingOptions(
                isEnabled: true,
                removeFillers: true,
                normalizePunctuation: true,
                capitalizeSentences: true,
                useContextualAI: true
            )
        )

        let aiProcessor = ContextualAITextProcessor(aiResponder: { _, _, _ in
            XCTFail("Synchronous process() must not invoke async AI responder")
            return "unused"
        })
        let syncResult = try aiProcessor.process("um i watched naroo toe", options: .contextualDefault)
        XCTAssertEqual(syncResult.processedText, "I watched naroo toe.")
        XCTAssertEqual(syncResult.removedFillerCount, 1)
        XCTAssertFalse(syncResult.didApplyContextualAI)
    }

    func testContextualAIHappyPathCorrectsPhoneticProperNounAndPassesTargetApp() async {
        let capture = PromptCapture()
        let aiProcessor = ContextualAITextProcessor(aiResponder: { _, prompt, maxTokens in
            await capture.record(prompt: prompt, maxTokens: maxTokens)
            return "I watched Naruto yesterday."
        })

        var options = TextProcessingOptions.contextualDefault
        options.targetAppName = "Slack"

        let raw = "um i watched naroo toe yesterday"
        let result = await aiProcessor.processAsync(raw, options: options)

        XCTAssertEqual(result.rawText, raw)
        XCTAssertEqual(result.processedText, "I watched Naruto yesterday.")
        XCTAssertTrue(result.didApplyCleanup)
        XCTAssertFalse(result.usedFallback)
        XCTAssertEqual(result.removedFillerCount, 1)
        XCTAssertTrue(result.didApplyContextualAI)

        let captured = await capture.latest()
        XCTAssertEqual(captured?.maxTokens, 96)
        XCTAssertTrue(captured?.prompt.contains("Slack") == true)
        XCTAssertTrue(captured?.prompt.contains("I watched naroo toe yesterday.") == true)

        let twoWordProcessor = ContextualAITextProcessor(aiResponder: { _, _, _ in "Naruto." })
        let shortResult = await twoWordProcessor.processAsync("naroo toe", options: .contextualDefault)
        XCTAssertEqual(shortResult.processedText, "Naruto.")
        XCTAssertTrue(shortResult.didApplyContextualAI)
        XCTAssertFalse(shortResult.usedFallback)
    }

    func testContextualAITimeoutFallsBackToDeterministicText() async {
        let aiProcessor = ContextualAITextProcessor(
            timeoutSeconds: 0.05,
            aiResponder: { _, _, _ in
                try await Task.sleep(for: .seconds(1.0))
                return "Should never arrive"
            }
        )

        let raw = "um i watched naroo toe"
        let result = await aiProcessor.processAsync(raw, options: .contextualDefault)

        XCTAssertEqual(result.rawText, raw)
        XCTAssertEqual(result.processedText, "I watched naroo toe.")
        XCTAssertTrue(result.didApplyCleanup)
        XCTAssertTrue(result.usedFallback)
        XCTAssertEqual(result.removedFillerCount, 1)
        XCTAssertFalse(result.didApplyContextualAI)
    }

    func testContextualAIErrorAndGuardrailMetaChatterFallBackToDeterministicText() async {
        let errorProcessor = ContextualAITextProcessor(aiResponder: { _, _, _ in
            throw TextProcessingError.processingFailed("model error")
        })
        let errorResult = await errorProcessor.processAsync("um hello world", options: .contextualDefault)
        XCTAssertEqual(errorResult.rawText, "um hello world")
        XCTAssertEqual(errorResult.processedText, "Hello world.")
        XCTAssertTrue(errorResult.usedFallback)
        XCTAssertFalse(errorResult.didApplyContextualAI)

        let badResponses = [
            "",
            "   \n\t ",
            "Sure, here is the corrected transcript: Hello world.",
            "Here is the corrected text: Hello world.",
            "I cannot help with that request.",
            "As an AI language model, I only fix transcripts."
        ]

        for bad in badResponses {
            let guardrailProcessor = ContextualAITextProcessor(aiResponder: { _, _, _ in bad })
            let result = await guardrailProcessor.processAsync("um hello world", options: .contextualDefault)
            XCTAssertEqual(result.processedText, "Hello world.", "Failed to reject bad output: \(bad)")
            XCTAssertTrue(result.usedFallback, "Expected usedFallback for bad output: \(bad)")
            XCTAssertFalse(result.didApplyContextualAI, "Expected didApplyContextualAI == false for: \(bad)")
        }

        // Legitimate dictations starting with "Sure" or "Suresh" must not be falsely rejected.
        let sureProcessor = ContextualAITextProcessor(aiResponder: { _, _, _ in "Sure, let's meet at 5." })
        let sureResult = await sureProcessor.processAsync("sure lets meet at 5", options: .contextualDefault)
        XCTAssertEqual(sureResult.processedText, "Sure, let's meet at 5.")
        XCTAssertFalse(sureResult.usedFallback)
        XCTAssertTrue(sureResult.didApplyContextualAI)

        let sureshProcessor = ContextualAITextProcessor(aiResponder: { _, _, _ in "Suresh is joining soon." })
        let sureshResult = await sureshProcessor.processAsync("suresh is joining soon", options: .contextualDefault)
        XCTAssertEqual(sureshResult.processedText, "Suresh is joining soon.")
        XCTAssertFalse(sureshResult.usedFallback)
        XCTAssertTrue(sureshResult.didApplyContextualAI)
    }

    func testContextualAILengthExplosionAndTruncationFallBackToDeterministicText() async {
        let explodingProcessor = ContextualAITextProcessor(aiResponder: { _, _, _ in
            "This is a wildly expanded paragraph that adds way too many extra words and sentences that were never spoken by the user."
        })
        let raw = "hello world"
        let exploded = await explodingProcessor.processAsync(raw, options: .contextualDefault)
        XCTAssertEqual(exploded.rawText, raw)
        XCTAssertEqual(exploded.processedText, "Hello world.")
        XCTAssertTrue(exploded.usedFallback)
        XCTAssertFalse(exploded.didApplyContextualAI)

        let truncatingProcessor = ContextualAITextProcessor(aiResponder: { _, _, _ in "Yes." })
        let longRaw = "this is a much longer sentence that should never shrink to one word"
        let truncated = await truncatingProcessor.processAsync(longRaw, options: .contextualDefault)
        XCTAssertEqual(truncated.rawText, longRaw)
        XCTAssertEqual(
            truncated.processedText,
            "This is a much longer sentence that should never shrink to one word."
        )
        XCTAssertTrue(truncated.usedFallback)
        XCTAssertFalse(truncated.didApplyContextualAI)
    }

    func testContextualAIBypassesWhenUseContextualAIDisabledOrUnavailableOrRawDisabled() async {
        let callCounter = PromptCapture()
        let aiProcessor = ContextualAITextProcessor(aiResponder: { _, prompt, maxTokens in
            await callCounter.record(prompt: prompt, maxTokens: maxTokens)
            return "Should not be called"
        })

        // 1. useContextualAI == false bypass
        let deterministicOnlyResult = await aiProcessor.processAsync("um hello world", options: .default)
        XCTAssertEqual(deterministicOnlyResult.processedText, "Hello world.")
        XCTAssertTrue(deterministicOnlyResult.didApplyCleanup)
        XCTAssertFalse(deterministicOnlyResult.usedFallback)
        XCTAssertEqual(deterministicOnlyResult.removedFillerCount, 1)
        XCTAssertFalse(deterministicOnlyResult.didApplyContextualAI)

        // 2. isEnabled == false raw bypass
        let rawInput = "  um , hello   world  "
        var disabledWithAI = TextProcessingOptions.raw
        disabledWithAI.useContextualAI = true
        let rawResult = await aiProcessor.processAsync(rawInput, options: disabledWithAI)
        XCTAssertEqual(rawResult.rawText, rawInput)
        XCTAssertEqual(rawResult.processedText, rawInput)
        XCTAssertFalse(rawResult.didApplyCleanup)
        XCTAssertFalse(rawResult.usedFallback)
        XCTAssertFalse(rawResult.didApplyContextualAI)

        // 3. Unavailable model bypass
        let unavailableProcessor = ContextualAITextProcessor(
            availabilityProvider: { false },
            aiResponder: { _, prompt, maxTokens in
                await callCounter.record(prompt: prompt, maxTokens: maxTokens)
                return "Should not be called"
            }
        )
        let unavailableResult = await unavailableProcessor.processAsync("um hello world", options: .contextualDefault)
        XCTAssertEqual(unavailableResult.processedText, "Hello world.")
        XCTAssertFalse(unavailableResult.usedFallback)
        XCTAssertFalse(unavailableResult.didApplyContextualAI)

        let totalCalls = await callCounter.count()
        XCTAssertEqual(totalCalls, 0)
    }

    // MARK: - Partial Live-Streaming Cleanup

    func testPartialCleanupStripsArtifactsAndCapitalizesWithoutAppendingTrailingPeriod() throws {
        var partialOptions = TextProcessingOptions.default
        XCTAssertFalse(partialOptions.isPartial)
        partialOptions.isPartial = true

        let singlePartial = try processor.process("  <unk>▁um   hello   world  ", options: partialOptions)
        XCTAssertEqual(singlePartial.processedText, "Hello world")
        XCTAssertTrue(singlePartial.didApplyCleanup)
        XCTAssertEqual(singlePartial.removedFillerCount, 1)

        let multiSentencePartial = try processor.process("first sentence. ▁second   part", options: partialOptions)
        XCTAssertEqual(multiSentencePartial.processedText, "First sentence. Second part")

        let explicitQuestionPartial = try processor.process("is this working ?", options: partialOptions)
        XCTAssertEqual(explicitQuestionPartial.processedText, "Is this working?")

        let finalResult = try processor.process("  <unk>▁um   hello   world  ", options: .default)
        XCTAssertEqual(finalResult.processedText, "Hello world.")

        var disabledPartial = TextProcessingOptions.raw
        disabledPartial.isPartial = true
        let rawInput = "  <unk>▁hello  "
        let rawResult = try processor.process(rawInput, options: disabledPartial)
        XCTAssertEqual(rawResult.processedText, rawInput)
        XCTAssertFalse(rawResult.didApplyCleanup)
    }

    // MARK: - Custom Vocabulary & Snippets

    func testVocabularyStorePersistsAtomicallyAsISO8601JSON() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HushVocabTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("vocabulary.json")

        let entries = [
            VocabularyEntry(spoken: "dora emon", replacement: "Doraemon", kind: .spelling),
            VocabularyEntry(spoken: "my email", replacement: "hyder@example.com", kind: .snippet),
            VocabularyEntry(spoken: "old trigger", replacement: "Ignored", kind: .snippet, isEnabled: false)
        ]

        let writer = VocabularyStore(fileURL: fileURL)
        XCTAssertTrue(writer.save(entries))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let rawJSON = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(rawJSON.contains("\"updatedAt\""))
        XCTAssertTrue(rawJSON.contains("Z\"")) // ISO8601 UTC timestamp marker

        let reader = VocabularyStore(fileURL: fileURL)
        XCTAssertEqual(reader.load(), entries)
        XCTAssertEqual(reader.currentEntries(), entries)

        reader.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(reader.load(), [])
    }

    func testVocabularyReplacementLongestMatchCaseInsensitiveAndWordBoundaries() {
        let entries = [
            VocabularyEntry(spoken: "my email", replacement: "hyder@example.com", kind: .snippet),
            VocabularyEntry(spoken: "my work email", replacement: "work@company.com", kind: .snippet),
            VocabularyEntry(spoken: "parakeet", replacement: "Parakeet", kind: .spelling),
            VocabularyEntry(spoken: "cat", replacement: "CAT", kind: .spelling),
            VocabularyEntry(spoken: "hyder", replacement: "Hyder", kind: .spelling, isEnabled: false),
            VocabularyEntry(spoken: "chain a", replacement: "chain b", kind: .snippet),
            VocabularyEntry(spoken: "chain b", replacement: "SHOULD_NOT_CHAIN", kind: .snippet)
        ]

        let result = VocabularyStore.apply(
            to: "Send to MY WORK EMAIL and my email, plus parakeet. The scatter category is not a cat! Say hyder and chain a.",
            entries: entries
        )

        XCTAssertEqual(
            result,
            "Send to work@company.com and hyder@example.com, plus Parakeet. The scatter category is not a CAT! Say hyder and chain b."
        )
    }

    func testVocabularyRelevantHintsUsesFuzzyAndPhoneticMatchingAndCapsCount() {
        let entries = [
            VocabularyEntry(spoken: "Hyder", replacement: "Hyder", kind: .spelling),
            VocabularyEntry(spoken: "Doraemon", replacement: "Doraemon", kind: .spelling),
            VocabularyEntry(spoken: "Parakeet", replacement: "Parakeet", kind: .spelling),
            VocabularyEntry(spoken: "Naruto", replacement: "Naruto", kind: .spelling),
            VocabularyEntry(spoken: "Kubernetes", replacement: "Kubernetes", kind: .spelling),
            VocabularyEntry(spoken: "my email", replacement: "hyder@example.com", kind: .snippet),
            VocabularyEntry(spoken: "UnrelatedTerm", replacement: "Xyzzyplugh", kind: .spelling),
            VocabularyEntry(spoken: "DisabledBrand", replacement: "DisabledBrand", kind: .spelling, isEnabled: false)
        ]

        let hints = VocabularyStore.relevantHints(
            for: "i talked to hider about para keet, dora emon, and naroo toe using kuber netes",
            in: entries,
            maxCount: 12
        )
        let names = Set(hints.map(\.replacement))
        XCTAssertTrue(names.contains("Hyder"))
        XCTAssertTrue(names.contains("Doraemon"))
        XCTAssertTrue(names.contains("Parakeet"))
        XCTAssertTrue(names.contains("Naruto"))
        XCTAssertTrue(names.contains("Kubernetes"))
        XCTAssertFalse(names.contains("hyder@example.com"))
        XCTAssertFalse(names.contains("Xyzzyplugh"))
        XCTAssertFalse(names.contains("DisabledBrand"))

        let capped = VocabularyStore.relevantHints(
            for: "hider para keet dora emon naroo toe kuber netes",
            in: entries,
            maxCount: 2
        )
        XCTAssertEqual(capped.count, 2)
    }

    func testDeterministicPipelineAppliesVocabularyEntriesAndRespectsBackwardsCompatibility() throws {
        var options = TextProcessingOptions.default
        options.vocabularyEntries = [
            VocabularyEntry(spoken: "my email", replacement: "hyder@example.com", kind: .snippet),
            VocabularyEntry(spoken: "k8s", replacement: "Kubernetes", kind: .spelling)
        ]

        let result = try processor.process("um send k8s logs to my email", options: options)
        XCTAssertEqual(result.processedText, "Send Kubernetes logs to hyder@example.com")
        XCTAssertEqual(result.removedFillerCount, 1)

        // Ensure legacy JSON without new fields still decodes safely.
        let legacyJSON = """
        {
          "isEnabled": true,
          "removeFillers": true,
          "normalizePunctuation": true,
          "capitalizeSentences": true
        }
        """
        let decoded = try JSONDecoder().decode(TextProcessingOptions.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.vocabularyEntries, [])
        XCTAssertFalse(decoded.voiceCommandsEnabled)
        XCTAssertFalse(decoded.useContextualAI)
    }

    // MARK: - Voice Editing Commands

    func testVoiceCommandProcessorOnlySupportsScratchThatDeletingLastWord() {
        let commands = VoiceCommandProcessor()
        XCTAssertEqual(VoiceCommand.allCases, [.scratchThat])

        let waitScratch = commands.process("wait scratch that")
        XCTAssertEqual(waitScratch.text, "")
        XCTAssertEqual(waitScratch.appliedCommands, [.scratchThat])
        XCTAssertTrue(waitScratch.didScratch)

        let secondSentence = commands.process("First sentence. Second sentence scratch that")
        XCTAssertEqual(secondSentence.text, "First sentence. Second")
        XCTAssertTrue(secondSentence.didScratch)

        let punctuatedSecond = commands.process("First sentence. Second sentence, scratch that.")
        XCTAssertEqual(punctuatedSecond.text, "First sentence. Second")
        XCTAssertTrue(punctuatedSecond.didScratch)

        let midStream = commands.process("First sentence. Wrong thought scratch that Right thought.")
        XCTAssertEqual(midStream.text, "First sentence. Wrong Right thought.")
        XCTAssertTrue(midStream.didScratch)

        // All other previously supported voice commands must remain plain text untouched.
        XCTAssertEqual(commands.process("hello new line world").text, "hello new line world")
        XCTAssertEqual(commands.process("hello new paragraph world").text, "hello new paragraph world")
        XCTAssertEqual(commands.process("hello period").text, "hello period")
        XCTAssertEqual(commands.process("hello comma world").text, "hello comma world")
        XCTAssertEqual(commands.process("hello delete last word").text, "hello delete last word")
        XCTAssertEqual(commands.process("hello start over").text, "hello start over")
        XCTAssertEqual(commands.process("hello clear all").text, "hello clear all")
        XCTAssertEqual(commands.process("hello undo").text, "hello undo")
        XCTAssertEqual(commands.process("don't scratch that itch").text, "don't scratch that itch")
        XCTAssertTrue(VoiceCommandProcessor.containsScratchThat("hello Scratch That"))
        XCTAssertFalse(VoiceCommandProcessor.containsScratchThat("hello world"))
    }

    func testVocabularyApplyDoesNotFuzzyCorruptCommonEnglishWords() {
        let entries = [
            VocabularyEntry(spoken: "Claude", replacement: "Claude", kind: .spelling),
            VocabularyEntry(spoken: "Slate", replacement: "Slate", kind: .spelling),
            VocabularyEntry(spoken: "Swift", replacement: "Swift", kind: .spelling),
            VocabularyEntry(spoken: "Notion", replacement: "Notion", kind: .spelling),
            VocabularyEntry(spoken: "Codex", replacement: "Codex", kind: .spelling),
            VocabularyEntry(spoken: "Docker", replacement: "Docker", kind: .spelling),
            VocabularyEntry(spoken: "Hush", replacement: "Hush", kind: .spelling),
            VocabularyEntry(spoken: "ex code", replacement: "Xcode", kind: .spelling)
        ]

        let input = "The cloud state shift motion coder locker hash in ex code."
        let result = VocabularyStore.apply(to: input, entries: entries)
        XCTAssertEqual(result, "The cloud state shift motion coder locker hash in Xcode.")
    }

    func testVoiceCommandIdiomGuardsAndEmDashHandling() {
        let commands = VoiceCommandProcessor()

        // Idiomatic uses must stay untouched and not register as triggers.
        XCTAssertEqual(commands.process("scratch that off the list").text, "scratch that off the list")
        XCTAssertFalse(commands.process("scratch that off the list").didScratch)
        XCTAssertEqual(commands.process("scratch that idea").text, "scratch that idea")
        XCTAssertFalse(commands.process("scratch that idea").didScratch)
        XCTAssertFalse(VoiceCommandProcessor.containsScratchThat("scratch that off the list"))
        XCTAssertFalse(VoiceCommandProcessor.containsScratchThat("scratch that idea"))

        // Punctuation-only em dash token should not be deleted as a standalone word.
        let emDashResult = commands.process("Hello, — scratch that")
        XCTAssertTrue(emDashResult.didScratch)
        XCTAssertFalse(emDashResult.text.contains("Hello"), "Expected word 'Hello' to be scratched rather than only '—', got: \(emDashResult.text)")
    }
}

private actor PromptCapture {
    struct Entry: Sendable {
        let prompt: String
        let maxTokens: Int
    }

    private var entries: [Entry] = []

    func record(prompt: String, maxTokens: Int) {
        entries.append(Entry(prompt: prompt, maxTokens: maxTokens))
    }

    func latest() -> Entry? {
        entries.last
    }

    func count() -> Int {
        entries.count
    }
}

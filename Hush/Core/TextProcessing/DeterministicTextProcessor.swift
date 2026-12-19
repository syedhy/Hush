import Foundation

/// Sub-millisecond, zero-dependency deterministic text processor for V1 dictation cleanup.
public struct DeterministicTextProcessor: TextProcessingEngine, Sendable {
    private static let verbalFillers: Set<String> = [
        "um", "uh", "er", "erm", "ah", "uhm", "mm", "hmm"
    ]

    private static let stutterWords: Set<String> = [
        "a", "an", "the",
        "i", "we", "they", "he", "she", "it",
        "my", "our", "your",
        "this", "these", "those",
        "and", "or", "but", "to"
    ]

    private static let nonSentenceAbbreviations: Set<String> = [
        "e.g", "i.e", "etc", "vs", "mr", "mrs", "ms", "dr", "prof", "sr", "jr"
    ]

    private static let knownMixedCaseBrands: Set<String> = [
        "ios", "macos", "ipados", "watchos", "tvos", "visionos",
        "iphone", "ipad", "imac", "macbook",
        "ebay", "github", "gitlab", "youtube", "linkedin"
    ]

    private let voiceCommandProcessor = VoiceCommandProcessor()

    public init() {}

    public func process(
        _ rawText: String,
        options: TextProcessingOptions = .default
    ) throws -> TextProcessingResult {
        guard options.isEnabled else {
            return TextProcessingResult(
                rawText: rawText,
                processedText: rawText,
                didApplyCleanup: false,
                usedFallback: false,
                removedFillerCount: 0
            )
        }

        if rawText.isEmpty {
            return TextProcessingResult(
                rawText: rawText,
                processedText: rawText,
                didApplyCleanup: false,
                usedFallback: false,
                removedFillerCount: 0
            )
        }

        var working = Self.stripArtifactsAndNormalizeWhitespace(rawText)
        var appliedVoiceCommands: [VoiceCommand] = []
        var didScratch = false

        if options.voiceCommandsEnabled && !working.isEmpty {
            let commandResult = voiceCommandProcessor.process(working, isPartial: options.isPartial)
            working = commandResult.text
            appliedVoiceCommands = commandResult.appliedCommands
            didScratch = commandResult.didScratch

            if working.isEmpty {
                return TextProcessingResult(
                    rawText: rawText,
                    processedText: "",
                    didApplyCleanup: true,
                    usedFallback: false,
                    removedFillerCount: 0,
                    didApplyContextualAI: false,
                    didScratch: didScratch,
                    appliedVoiceCommands: appliedVoiceCommands
                )
            }
        }

        if options.normalizePunctuation && !working.isEmpty {
            working = Self.normalizePunctuationSpacing(in: working)
        }

        let preserveLineBreaks = false
        var removedFillerCount = 0
        if options.removeFillers && !working.isEmpty {
            let savedTrailingNewlines = preserveLineBreaks ? Self.trailingNewlineCount(in: working) : 0
            let fillerResult = Self.removeFillersAndStutters(in: working)
            working = fillerResult.text
            removedFillerCount = fillerResult.removedCount

            if savedTrailingNewlines > 0 {
                let currentTrailing = Self.trailingNewlineCount(in: working)
                if currentTrailing < savedTrailingNewlines {
                    working += String(repeating: "\n", count: savedTrailingNewlines - currentTrailing)
                }
            }

            if options.normalizePunctuation && !working.isEmpty {
                working = Self.normalizePunctuationSpacing(in: working)
            }
        }

        if !options.vocabularyEntries.isEmpty && !working.isEmpty {
            working = VocabularyStore.apply(to: working, entries: options.vocabularyEntries)
        }

        if options.capitalizeSentences && !working.isEmpty {
            working = Self.capitalizeSentenceStarts(in: working)
        }

        if options.normalizePunctuation && !options.isPartial && !working.isEmpty {
            working = Self.appendTrailingPeriodIfNeeded(to: working)
        }

        if preserveLineBreaks {
            working = Self.trimHorizontalWhitespacePreservingLineBreaks(working)
        } else {
            working = working.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return TextProcessingResult(
            rawText: rawText,
            processedText: working,
            didApplyCleanup: working != rawText || removedFillerCount > 0 || !appliedVoiceCommands.isEmpty,
            usedFallback: false,
            removedFillerCount: removedFillerCount,
            didApplyContextualAI: false,
            didScratch: didScratch,
            appliedVoiceCommands: appliedVoiceCommands
        )
    }

    private static func trailingNewlineCount(in input: String) -> Int {
        var count = 0
        var idx = input.endIndex
        while idx > input.startIndex {
            let prev = input.index(before: idx)
            if input[prev] == "\n" {
                count += 1
                idx = prev
            } else {
                break
            }
        }
        return min(2, count)
    }

    private static func trimHorizontalWhitespacePreservingLineBreaks(_ input: String) -> String {
        var result = input
        while let first = result.first, first == " " || first == "\t" {
            result.removeFirst()
        }
        while let last = result.last, last == " " || last == "\t" {
            result.removeLast()
        }
        // Cap trailing newlines to at most two so repeated commands never produce excessive blank space.
        var trailingNewlines = 0
        var idx = result.endIndex
        while idx > result.startIndex {
            let prev = result.index(before: idx)
            if result[prev] == "\n" {
                trailingNewlines += 1
                idx = prev
            } else {
                break
            }
        }
        if trailingNewlines > 2 {
            result = String(result[..<idx]) + "\n\n"
        }
        return result
    }

    // MARK: - Step 1: Artifacts & Whitespace

    private static func stripArtifactsAndNormalizeWhitespace(_ input: String) -> String {
        // Normalize CRLF/CR to LF and strip SentencePiece / control artifacts while preserving \n.
        let normalizedLineEndings = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let withoutUnk = stripCaseInsensitiveLiteral("<unk>", in: normalizedLineEndings, replacement: " ")

        var cleaned = String()
        cleaned.reserveCapacity(withoutUnk.count)

        let controlChars = CharacterSet.controlCharacters
        for scalar in withoutUnk.unicodeScalars {
            switch scalar.value {
            case 0x0A: // \n
                cleaned.unicodeScalars.append(scalar)
            case 0x09, 0x00A0, 0x2581: // \t, NBSP, SentencePiece '▁'
                cleaned.append(" ")
            case 0xFFFD: // Unicode replacement char
                continue
            default:
                if controlChars.contains(scalar) {
                    continue
                }
                cleaned.unicodeScalars.append(scalar)
            }
        }

        // Collapse repeated spaces per line, trim each line, preserve intentional line breaks (up to \n\n).
        let rawLines = cleaned.split(separator: "\n", omittingEmptySubsequences: false)
        var lines: [String] = []
        lines.reserveCapacity(rawLines.count)

        var consecutiveEmpty = 0
        for rawLine in rawLines {
            let collapsed = collapseHorizontalSpaces(String(rawLine))
            if collapsed.isEmpty {
                if !lines.isEmpty && consecutiveEmpty == 0 {
                    lines.append("")
                    consecutiveEmpty = 1
                }
            } else {
                lines.append(collapsed)
                consecutiveEmpty = 0
            }
        }

        while lines.last == "" {
            lines.removeLast()
        }

        return lines.joined(separator: "\n")
    }

    private static func stripCaseInsensitiveLiteral(
        _ literal: String,
        in input: String,
        replacement: String
    ) -> String {
        guard input.localizedCaseInsensitiveContains(literal) else {
            return input
        }
        var output = ""
        output.reserveCapacity(input.count)
        var searchStart = input.startIndex
        while let range = input.range(of: literal, options: [.caseInsensitive], range: searchStart..<input.endIndex) {
            output.append(contentsOf: input[searchStart..<range.lowerBound])
            output.append(replacement)
            searchStart = range.upperBound
        }
        output.append(contentsOf: input[searchStart..<input.endIndex])
        return output
    }

    private static func collapseHorizontalSpaces(_ line: String) -> String {
        var out = ""
        out.reserveCapacity(line.count)
        var sawSpace = true // trims leading spaces
        for ch in line {
            if ch == " " {
                if !sawSpace {
                    out.append(" ")
                    sawSpace = true
                }
            } else {
                out.append(ch)
                sawSpace = false
            }
        }
        if out.last == " " {
            out.removeLast()
        }
        return out
    }

    // MARK: - Step 2: Conservative Punctuation Normalization

    private static func normalizePunctuationSpacing(in text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let normalizedLines = lines.map { line -> String in
            let str = String(line)
            guard !str.isEmpty else { return "" }
            let stepA = removeStraySpaceBeforePunctuation(in: str)
            let stepB = ensureSingleSpaceAfterSentencePunctuation(in: stepA)
            return collapseHorizontalSpaces(stepB)
        }
        return normalizedLines.joined(separator: "\n")
    }

    private static func removeStraySpaceBeforePunctuation(in line: String) -> String {
        let chars = Array(line)
        var out: [Character] = []
        out.reserveCapacity(chars.count)

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == " ", !out.isEmpty, i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "," || next == "?" || next == "!" || next == ";" {
                    i += 1
                    continue
                }
                if next == ":" {
                    let afterColonIndex = i + 2
                    if afterColonIndex == chars.count || chars[afterColonIndex] == " " {
                        i += 1
                        continue
                    }
                }
                if next == "." {
                    var dotEnd = i + 1
                    while dotEnd < chars.count, chars[dotEnd] == "." {
                        dotEnd += 1
                    }
                    // Preserve leading-dot files/paths/decimals like `.env`, `./build`, `../foo`, `.5`.
                    if dotEnd == chars.count || chars[dotEnd] == " " || ")\"']}".contains(chars[dotEnd]) {
                        i += 1
                        continue
                    }
                }
            }
            out.append(ch)
            i += 1
        }
        return String(out)
    }

    private static func ensureSingleSpaceAfterSentencePunctuation(in line: String) -> String {
        let chars = Array(line)
        var out: [Character] = []
        out.reserveCapacity(chars.count + 4)

        for i in chars.indices {
            let ch = chars[i]
            out.append(ch)

            guard i + 1 < chars.count else { continue }
            let next = chars[i + 1]

            switch ch {
            case ",":
                // Protect thousands separators (`1,000`) and URLs.
                let isNumericGrouping = i > 0 && chars[i - 1].isNumber && next.isNumber
                if !isNumericGrouping,
                   next != " ",
                   !",.?!;:)\"']}".contains(next),
                   !isInsideURLOrPath(chars, at: i) {
                    out.append(" ")
                }

            case ";":
                if next != " ",
                   (next.isLetter || next.isNumber),
                   !isInsideURLOrPath(chars, at: i),
                   !isPrecededByAmpersandEntity(chars, semicolonIndex: i) {
                    out.append(" ")
                }

            case "?", "!":
                if next.isLetter, !isInsideURLOrPath(chars, at: i) {
                    out.append(" ")
                }

            case ":":
                // Never split host:port (`localhost:8080`), time (`12:30`), URLs (`https://`), `::`, or URI schemes.
                if next.isLetter,
                   i > 0,
                   chars[i - 1].isLetter,
                   !isInsideURLOrPath(chars, at: i),
                   !isURISchemeColon(chars, colonIndex: i) {
                    out.append(" ")
                }

            case ".":
                // Only insert space after `.` when a lowercase word (>= 2 chars) ends a sentence and the next word
                // starts with Uppercase+lowercase (`home.Then`), keeping domains (`example.com`), `Node.js`,
                // `System.String`, decimals (`3.14`), versions (`v1.2.3`), paths (`/usr/local/bin`), and `...` intact.
                if next.isLetter,
                   next.isUppercase,
                   i + 2 < chars.count,
                   chars[i + 2].isLowercase,
                   isPrecededByLowercaseWord(chars, dotIndex: i),
                   !isInsideURLOrPath(chars, at: i) {
                    out.append(" ")
                }

            default:
                break
            }
        }

        return String(out)
    }

    private static func tokenSlice(in chars: [Character], containing index: Int) -> ArraySlice<Character> {
        var start = index
        while start > 0 && chars[start - 1] != " " {
            start -= 1
        }
        var end = index
        while end < chars.count && chars[end] != " " {
            end += 1
        }
        return chars[start..<end]
    }

    private static func isInsideURLOrPath(_ chars: [Character], at index: Int) -> Bool {
        let token = String(tokenSlice(in: chars, containing: index))
        let lower = token.lowercased()
        if lower.contains("://") || lower.hasPrefix("www.") {
            return true
        }
        if token.hasPrefix("/") || token.hasPrefix("./") || token.hasPrefix("../") || token.hasPrefix("~/") {
            return true
        }
        // Any multi-segment path token like `foo/bar`
        if token.contains("/") {
            return true
        }
        return false
    }

    private static func isURISchemeColon(_ chars: [Character], colonIndex: Int) -> Bool {
        let token = tokenSlice(in: chars, containing: colonIndex)
        guard let relativeColon = token.firstIndex(of: ":") else { return false }
        let before = token[..<relativeColon]
        let after = token[token.index(after: relativeColon)...]
        let beforeStr = String(before).lowercased()
        if ["http", "https", "mailto", "file", "ftp", "ssh", "tel"].contains(beforeStr) {
            return true
        }
        // e.g. `x-apple.systempreferences:com.apple.preference`
        if before.contains(".") || before.contains("-") || after.contains(".") || after.contains("/") {
            return true
        }
        return false
    }

    private static func isPrecededByAmpersandEntity(_ chars: [Character], semicolonIndex: Int) -> Bool {
        var idx = semicolonIndex - 1
        var count = 0
        while idx >= 0 && count < 10 {
            let ch = chars[idx]
            if ch == "&" { return count > 0 }
            if !ch.isLetter && !ch.isNumber && ch != "#" { return false }
            idx -= 1
            count += 1
        }
        return false
    }

    private static func isPrecededByLowercaseWord(_ chars: [Character], dotIndex: Int) -> Bool {
        guard dotIndex >= 2 else { return false }
        var idx = dotIndex - 1
        var letterCount = 0
        while idx >= 0 && chars[idx] != " " {
            let ch = chars[idx]
            guard ch.isLetter && ch.isLowercase else {
                return false
            }
            letterCount += 1
            idx -= 1
        }
        guard letterCount >= 2 else { return false }
        let wordStart = idx + 1
        let word = String(chars[wordStart..<dotIndex])
        return !nonSentenceAbbreviations.contains(word)
    }

    // MARK: - Step 3: Safe Filler & Stutter Removal

    private struct ParsedToken {
        var leadingPunct: String
        var core: String
        var trailingPunct: String

        var rendered: String {
            leadingPunct + core + trailingPunct
        }
    }

    private static func parseToken(_ raw: String) -> ParsedToken {
        let leadingSet = "\"'([{"
        let trailingSet = ",.!?;:\"')]}"

        var start = raw.startIndex
        while start < raw.endIndex && leadingSet.contains(raw[start]) {
            start = raw.index(after: start)
        }

        var end = raw.endIndex
        while end > start {
            let prev = raw.index(before: end)
            if trailingSet.contains(raw[prev]) {
                end = prev
            } else {
                break
            }
        }

        return ParsedToken(
            leadingPunct: String(raw[..<start]),
            core: String(raw[start..<end]),
            trailingPunct: String(raw[end...])
        )
    }

    private static func isVerbalFiller(_ core: String, previousToken: ParsedToken?) -> Bool {
        guard !core.isEmpty else { return false }
        let lower = core.lowercased()
        guard verbalFillers.contains(lower) else { return false }

        // Only match lowercase or Titlecase (`um`, `Um`), never ALL-CAPS acronyms like `ER`, `MM`, `AH`, `UM`.
        let isLower = core == lower
        let isTitle = core.first?.isUppercase == true && core.dropFirst() == lower.dropFirst()
        guard isLower || isTitle else { return false }

        // Preserve measurements such as `5 mm` or `10 mm`.
        if lower == "mm", let prev = previousToken, prev.core.last?.isNumber == true {
            return false
        }

        return true
    }

    private static func removeFillersAndStutters(in text: String) -> (text: String, removedCount: Int) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var totalRemoved = 0
        var processedLines: [String] = []
        processedLines.reserveCapacity(lines.count)

        var sentenceStart = true

        for rawLine in lines {
            let line = String(rawLine)
            if line.isEmpty {
                processedLines.append("")
                sentenceStart = true
                continue
            }

            let rawTokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            var kept: [ParsedToken] = []
            kept.reserveCapacity(rawTokens.count)

            // Pass A: Remove standalone verbal fillers.
            for rawTok in rawTokens {
                let tok = parseToken(rawTok)
                if tok.leadingPunct.isEmpty, isVerbalFiller(tok.core, previousToken: kept.last) {
                    totalRemoved += 1

                    let tHasComma = tok.trailingPunct.contains(",")
                    let tSentenceEnd = tok.trailingPunct.first(where: { ".!?".contains($0) })

                    if sentenceStart {
                        // Drop filler at sentence start completely.
                        continue
                    } else if !kept.isEmpty {
                        var prev = kept[kept.count - 1]
                        let prevHasComma = prev.trailingPunct.hasSuffix(",")

                        if let endPunct = tSentenceEnd {
                            if prevHasComma {
                                prev.trailingPunct.removeLast()
                            }
                            if !prev.trailingPunct.contains(where: { ".!?".contains($0) }) {
                                prev.trailingPunct.append(endPunct)
                            }
                            kept[kept.count - 1] = prev
                            sentenceStart = true
                        } else if prevHasComma && !tHasComma {
                            prev.trailingPunct.removeLast()
                            kept[kept.count - 1] = prev
                        }
                        // If both had commas or neither had comma: drop filler cleanly.
                        continue
                    }
                }

                kept.append(tok)
                sentenceStart = tokenEndsSentence(tok)
            }

            // Pass B: Collapse immediate stutters on common articles / short function words.
            var collapsed: [ParsedToken] = []
            collapsed.reserveCapacity(kept.count)

            for tok in kept {
                if var prev = collapsed.last,
                   prev.leadingPunct.isEmpty,
                   tok.leadingPunct.isEmpty,
                   (prev.trailingPunct.isEmpty || prev.trailingPunct == ","),
                   !tok.core.isEmpty,
                   prev.core.lowercased() == tok.core.lowercased(),
                   stutterWords.contains(prev.core.lowercased()) {
                    // Keep leading word casing (e.g. `The, the` -> `The`) and trailing punctuation of the second.
                    prev.trailingPunct = tok.trailingPunct
                    collapsed[collapsed.count - 1] = prev
                    totalRemoved += 1
                    continue
                }
                collapsed.append(tok)
            }

            let joined = collapsed.map(\.rendered).joined(separator: " ")
            if !joined.isEmpty {
                processedLines.append(joined)
                sentenceStart = collapsed.last.map(tokenEndsSentence) ?? true
            } else if processedLines.last != "" && !processedLines.isEmpty {
                // Avoid creating spurious blank lines when an entire line was fillers.
                sentenceStart = true
            }
        }

        while processedLines.last == "" {
            processedLines.removeLast()
        }
        while processedLines.first == "" {
            processedLines.removeFirst()
        }

        return (processedLines.joined(separator: "\n"), totalRemoved)
    }

    private static func tokenEndsSentence(_ tok: ParsedToken) -> Bool {
        if tok.trailingPunct.contains("!") || tok.trailingPunct.contains("?") {
            return true
        }
        if tok.trailingPunct.contains("."), !tok.trailingPunct.contains("..") {
            return !nonSentenceAbbreviations.contains(tok.core.lowercased())
        }
        return false
    }

    // MARK: - Step 4: Conservative Sentence Capitalization

    private static func capitalizeSentenceStarts(in text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var outLines: [String] = []
        outLines.reserveCapacity(lines.count)
        var atSentenceStart = true

        for rawLine in lines {
            let line = String(rawLine)
            if line.isEmpty {
                outLines.append("")
                atSentenceStart = true
                continue
            }

            let rawTokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            var outTokens: [String] = []
            outTokens.reserveCapacity(rawTokens.count)

            for rawTok in rawTokens {
                var tok = parseToken(rawTok)
                if atSentenceStart && shouldCapitalizeSentenceStartCore(tok.core) {
                    if let first = tok.core.first {
                        tok.core = String(first).uppercased() + tok.core.dropFirst()
                    }
                }
                outTokens.append(tok.rendered)
                atSentenceStart = tokenEndsSentence(tok)
            }

            outLines.append(outTokens.joined(separator: " "))
            // Intentional line break starts a new line/sentence.
            atSentenceStart = true
        }

        return outLines.joined(separator: "\n")
    }

    private static func shouldCapitalizeSentenceStartCore(_ core: String) -> Bool {
        guard let first = core.first, first.isLetter && first.isLowercase else {
            return false
        }
        // Only capitalize ordinary lowercase prose words.
        // Preserves `iOS`, `macOS`, `iPhone`, `camelCase`, `eBay`, `v1.2.3`, `example.com`,
        // `/usr/local/bin`, `localhost:8080`, `foo_bar`, `kVK_Space`, and ALL-CAPS acronyms.
        for ch in core {
            if (ch.isLetter && ch.isLowercase) || ch == "'" || ch == "’" || ch == "-" {
                continue
            }
            return false
        }
        return true
    }

    // MARK: - Step 5: Trailing Terminal Period

    private static func appendTrailingPeriodIfNeeded(to text: String) -> String {
        if text.hasSuffix("\n") {
            return text
        }
        let allTokens = text.split(whereSeparator: \.isWhitespace)
        guard allTokens.count >= 2, let lastSub = allTokens.last else {
            return text
        }

        // Check if text already ends with terminal or continuing punctuation.
        var checkEnd = text.endIndex
        while checkEnd > text.startIndex {
            let prev = text.index(before: checkEnd)
            let ch = text[prev]
            if "\"')]}".contains(ch) {
                checkEnd = prev
                continue
            }
            if ".!?,;:-—".contains(ch) {
                return text
            }
            break
        }

        let lastTokenRaw = String(lastSub)
        let parsedLast = parseToken(lastTokenRaw)
        let candidate = parsedLast.core

        if candidate.isEmpty || isNonProseEndingToken(candidate, fullToken: lastTokenRaw) {
            return text
        }

        return text + "."
    }

    private static func isNonProseEndingToken(_ core: String, fullToken: String) -> Bool {
        let lower = core.lowercased()

        // URLs and paths.
        if lower.contains("://") || lower.hasPrefix("www.") ||
            fullToken.hasPrefix("/") || fullToken.hasPrefix("./") || fullToken.hasPrefix("../") || fullToken.hasPrefix("~/") ||
            core.contains("/") || core.contains("\\") {
            return true
        }

        // Code/math/port/time/version/domain symbols or internal dots.
        let nonProseSymbols = "_+=<>()[]{}*&|^~`$#@:."
        if core.contains(where: { nonProseSymbols.contains($0) }) ||
            fullToken.contains(where: { "_+=<>/*&|^~`$#@:".contains($0) }) {
            return true
        }

        // Known mixed-case brand names (e.g., `iOS`, `macOS`, `iPhone`, `eBay`) count as prose words here.
        if knownMixedCaseBrands.contains(lower) {
            return false
        }

        // Detect code identifiers such as `camelCase`, `SwiftUI`, `CGEventTap`, `TextProcessingEngine`.
        if let first = core.first {
            if first.isLowercase && core.contains(where: \.isUppercase) {
                return true
            }
            if first.isUppercase {
                var uppercaseHumps = 0
                var inUppercase = false
                for ch in core where ch.isLetter {
                    if ch.isUppercase {
                        if !inUppercase {
                            uppercaseHumps += 1
                            inUppercase = true
                        }
                    } else {
                        inUppercase = false
                    }
                }
                if uppercaseHumps >= 2 {
                    return true
                }
            }
        }

        return false
    }
}

import Foundation

/// Spoken editing command recognized deterministically by `VoiceCommandProcessor`.
public enum VoiceCommand: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case scratchThat
}

/// Output of a `VoiceCommandProcessor` pass, including metadata for live dictation handling.
public struct VoiceCommandResult: Equatable, Sendable {
    public let text: String
    public let appliedCommands: [VoiceCommand]
    public let didScratch: Bool

    public init(
        text: String,
        appliedCommands: [VoiceCommand] = [],
        didScratch: Bool = false
    ) {
        self.text = text
        self.appliedCommands = appliedCommands
        self.didScratch = didScratch
    }
}

/// Fast, zero-latency deterministic processor supporting only the `"scratch that"` voice command
/// (deletes the immediately preceding single word) plus trailing `"That's it Hush"` stop-phrase stripping.
public struct VoiceCommandProcessor: Sendable {
    private static let scratchPrecedingGuards: Set<String> = [
        "don't", "dont", "didn't", "didnt", "won't", "wont",
        "can't", "cant", "cannot", "shouldn't", "shouldnt",
        "wouldn't", "wouldnt", "couldn't", "couldnt",
        "never", "not", "to", "will", "would", "might"
    ]

    private static let scratchFollowingGuards: Set<String> = [
        "itch", "car", "paint", "paintwork", "surface", "spot",
        "screen", "door", "table", "couch", "wall", "floor",
        "record", "back", "glass", "finish", "wood"
    ]

    /// Predefined hands-free stop phrase.
    public static let stopPhrase = "That's it Hush"

    public init() {}

    /// Returns `true` when `rawText` contains a `"scratch that"` trigger phrase.
    public static func containsScratchThat(_ rawText: String) -> Bool {
        rawText.range(of: "scratch that", options: [.caseInsensitive]) != nil
    }

    /// Strips the strict trailing stop phrase `"That's it Hush"` (case-insensitively, ignoring
    /// trailing punctuation) and removes any dangling trailing `"that's it"` fragment.
    public static func stripTrailingStopPhrase(
        from text: String,
        wakePhrase: String = "Hey Hush"
    ) -> (text: String, didTriggerStop: Bool) {
        _ = wakePhrase
        guard !text.isEmpty else {
            return (text, false)
        }

        var matchEnd = text.endIndex
        while matchEnd > text.startIndex {
            let prev = text.index(before: matchEnd)
            let ch = text[prev]
            if ch.isWhitespace || ".!?,".contains(ch) {
                matchEnd = prev
            } else {
                break
            }
        }
        guard matchEnd > text.startIndex else {
            return (text, false)
        }

        let candidateSlice = text[..<matchEnd]
        let stopCandidates: [[String]] = [
            ["that's", "it", "hush"],
            ["thats", "it", "hush"]
        ]

        for phraseTokens in stopCandidates {
            if let cutIndex = matchTrailingTokens(phraseTokens, in: candidateSlice, fullText: text) {
                let remaining = trimTrailingSeparators(String(text[..<cutIndex]))
                return (remaining, true)
            }
        }

        return (text, false)
    }

    /// Processes `"scratch that"` left-to-right, deleting only the single preceding word.
    public func process(_ text: String, isPartial: Bool = false) -> VoiceCommandResult {
        _ = isPartial
        guard !text.isEmpty else {
            return VoiceCommandResult(text: text)
        }

        var working = text
        var applied: [VoiceCommand] = []
        var didScratch = false
        var searchStart = working.startIndex

        let maxIterations = 64
        var iterations = 0

        while iterations < maxIterations, searchStart < working.endIndex {
            guard let range = findNextScratchThat(in: working, from: searchStart) else {
                break
            }
            iterations += 1

            let replacement = applyDeleteLastWord(replacing: range, in: working)
            working = replacement.text
            searchStart = replacement.resumeIndex
            applied.append(.scratchThat)
            didScratch = true
        }

        return VoiceCommandResult(
            text: working,
            appliedCommands: applied,
            didScratch: didScratch
        )
    }

    // MARK: - Private Helpers

    private func findNextScratchThat(in text: String, from start: String.Index) -> Range<String.Index>? {
        var cursor = start
        while cursor < text.endIndex,
              let range = text.range(of: "scratch that", options: [.caseInsensitive], range: cursor..<text.endIndex) {
            if hasWordBoundaries(range, in: text), !isFalsePositive(range: range, in: text) {
                return range
            }
            cursor = text.index(after: range.lowerBound)
        }
        return nil
    }

    private func hasWordBoundaries(_ range: Range<String.Index>, in text: String) -> Bool {
        if range.lowerBound > text.startIndex {
            let prev = text[text.index(before: range.lowerBound)]
            if prev.isLetter || prev.isNumber || prev == "_" {
                return false
            }
        }
        if range.upperBound < text.endIndex {
            let next = text[range.upperBound]
            if next.isLetter || next.isNumber || next == "_" {
                return false
            }
        }
        return true
    }

    private func isFalsePositive(range: Range<String.Index>, in text: String) -> Bool {
        if let prev = immediatelyPrecedingWord(before: range.lowerBound, in: text),
           Self.scratchPrecedingGuards.contains(prev) {
            return true
        }
        if let next = immediatelyFollowingWord(after: range.upperBound, in: text),
           Self.scratchFollowingGuards.contains(next) {
            return true
        }
        return false
    }

    private func applyDeleteLastWord(
        replacing range: Range<String.Index>,
        in text: String
    ) -> (text: String, resumeIndex: String.Index) {
        var beforeEnd = range.lowerBound
        while beforeEnd > text.startIndex {
            let prev = text.index(before: beforeEnd)
            let ch = text[prev]
            if ch == " " || ch == "\t" || ch == "," || ch == "." || ch == "!" || ch == "?" || ch == ";" || ch == ":" {
                beforeEnd = prev
            } else {
                break
            }
        }

        // Delete exactly one word before `beforeEnd`.
        var cutStart = beforeEnd
        while cutStart > text.startIndex {
            let prev = text.index(before: cutStart)
            let ch = text[prev]
            if ch.isWhitespace || ch.isNewline {
                break
            }
            cutStart = prev
        }

        var prefix = String(text[..<cutStart])
        while let last = prefix.last, last == " " || last == "\t" {
            prefix.removeLast()
        }

        var afterStart = range.upperBound
        while afterStart < text.endIndex {
            let ch = text[afterStart]
            if ".!?,;:".contains(ch) || ch == " " || ch == "\t" {
                afterStart = text.index(after: afterStart)
            } else {
                break
            }
        }
        let suffix = String(text[afterStart...])

        let combined: String
        if prefix.isEmpty {
            combined = suffix
        } else if suffix.isEmpty {
            combined = prefix
        } else if prefix.hasSuffix("\n") || suffix.hasPrefix("\n") {
            combined = prefix + suffix
        } else {
            combined = prefix + " " + suffix
        }

        let offset = min(prefix.count, combined.count)
        let resume = combined.index(combined.startIndex, offsetBy: offset)
        return (combined, resume)
    }

    private static func matchTrailingTokens(
        _ tokens: [String],
        in slice: Substring,
        fullText: String
    ) -> String.Index? {
        var cursor = slice.endIndex
        for (offset, expected) in tokens.reversed().enumerated() {
            if offset > 0 {
                var sawSeparator = false
                while cursor > slice.startIndex {
                    let prev = fullText.index(before: cursor)
                    let ch = fullText[prev]
                    if ch == " " || ch == "\t" || ch == "," {
                        if ch == " " || ch == "\t" {
                            sawSeparator = true
                        }
                        cursor = prev
                    } else {
                        break
                    }
                }
                guard sawSeparator else { return nil }
            }

            let tokenEnd = cursor
            while cursor > slice.startIndex {
                let prev = fullText.index(before: cursor)
                let ch = fullText[prev]
                if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" || ch == "_" {
                    cursor = prev
                } else {
                    break
                }
            }
            let actual = String(fullText[cursor..<tokenEnd])
                .lowercased()
                .replacingOccurrences(of: "’", with: "'")
            guard actual == expected else { return nil }
        }
        return cursor
    }

    private static func trimTrailingSeparators(_ text: String) -> String {
        var remaining = text
        while let last = remaining.last, last == " " || last == "\t" {
            remaining.removeLast()
        }
        while let last = remaining.last, last == "," || last == "-" || last == "—" || last == "–" {
            remaining.removeLast()
            while let ch = remaining.last, ch == " " || ch == "\t" {
                remaining.removeLast()
            }
        }
        return remaining
    }

    private func immediatelyPrecedingWord(before index: String.Index, in text: String) -> String? {
        var cursor = index
        while cursor > text.startIndex {
            let prev = text.index(before: cursor)
            if text[prev] == " " || text[prev] == "\t" {
                cursor = prev
            } else {
                break
            }
        }
        guard cursor > text.startIndex else { return nil }
        let lastChar = text[text.index(before: cursor)]
        guard lastChar.isLetter || lastChar.isNumber || lastChar == "'" || lastChar == "’" else {
            return nil
        }

        var wordStart = cursor
        while wordStart > text.startIndex {
            let prev = text.index(before: wordStart)
            let ch = text[prev]
            if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" {
                wordStart = prev
            } else {
                break
            }
        }
        return String(text[wordStart..<cursor])
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
    }

    private func immediatelyFollowingWord(after index: String.Index, in text: String) -> String? {
        var cursor = index
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == " " || ch == "\t" {
                cursor = text.index(after: cursor)
            } else {
                break
            }
        }
        guard cursor < text.endIndex else { return nil }
        let firstChar = text[cursor]
        guard firstChar.isLetter || firstChar.isNumber || firstChar == "'" || firstChar == "’" else {
            return nil
        }

        var wordEnd = cursor
        while wordEnd < text.endIndex {
            let ch = text[wordEnd]
            if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" {
                wordEnd = text.index(after: wordEnd)
            } else {
                break
            }
        }
        return String(text[cursor..<wordEnd])
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
    }
}

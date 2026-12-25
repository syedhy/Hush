import Foundation
import os

/// Distinguishes spelling/name hints from spoken phrase expansions.
public enum VocabularyKind: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case spelling
    case snippet

    public var displayName: String {
        switch self {
        case .spelling:
            return "Spelling"
        case .snippet:
            return "Snippet"
        }
    }
}

/// A single user-configured custom vocabulary entry or spoken text snippet.
public struct VocabularyEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var spoken: String
    public var replacement: String
    public var kind: VocabularyKind
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        spoken: String,
        replacement: String,
        kind: VocabularyKind = .spelling,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.spoken = spoken
        self.replacement = replacement
        self.kind = kind
        self.isEnabled = isEnabled
    }
}

/// Atomic ISO8601 JSON store for custom vocabulary entries and snippets.
///
/// Supports deterministic longest-match-first replacement (`apply(to:)`) and lightweight
/// fuzzy/phonetic hint selection (`relevantHints(for:maxCount:)`) for on-device AI context prompts.
public final class VocabularyStore: Sendable {
    private static let logger = Logger(subsystem: "com.hyder.Hush", category: "VocabularyStore")

    private struct PersistedVocabularyFile: Codable, Sendable {
        var version: Int
        var updatedAt: Date
        var entries: [VocabularyEntry]
    }

    public let fileURL: URL

    private let lock = NSLock()
    private final class Box: @unchecked Sendable {
        var entries: [VocabularyEntry] = []
    }
    private let cache = Box()

    public init(fileURL: URL? = nil) {
        let resolvedURL = fileURL ?? Self.defaultFileURL()
        self.fileURL = resolvedURL
        let loaded = Self.readFromDisk(at: resolvedURL)
        cache.entries = loaded
    }

    public static func defaultFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Hush", isDirectory: true)
            .appendingPathComponent("vocabulary.json", isDirectory: false)
    }

    /// Loads entries from disk, refreshes the in-memory snapshot, and returns them.
    /// Returns an empty list gracefully if the file does not exist or cannot be decoded.
    public func load() -> [VocabularyEntry] {
        let loaded = Self.readFromDisk(at: fileURL)
        lock.withLock {
            cache.entries = loaded
        }
        return loaded
    }

    /// Atomically persists entries as ISO8601 JSON and updates the in-memory snapshot.
    @discardableResult
    public func save(_ entries: [VocabularyEntry]) -> Bool {
        let payload = PersistedVocabularyFile(
            version: 1,
            updatedAt: Date(),
            entries: entries
        )
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(payload)
            try data.write(to: fileURL, options: .atomic)
            lock.withLock {
                cache.entries = entries
            }
            return true
        } catch {
            return false
        }
    }

    /// Removes the persisted vocabulary file and clears the in-memory snapshot.
    public func clear() {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        lock.withLock {
            cache.entries = []
        }
    }

    /// Returns the current cached entries without touching disk.
    public func currentEntries() -> [VocabularyEntry] {
        lock.withLock {
            cache.entries
        }
    }

    /// Deterministically replaces matching enabled triggers in `text` using cached entries.
    public func apply(to text: String) -> String {
        let snapshot = currentEntries()
        return Self.apply(to: text, entries: snapshot)
    }

    /// Returns up to `maxCount` relevant enabled `.spelling` entries for `text` using cached entries.
    public func relevantHints(for text: String, maxCount: Int = 12) -> [VocabularyEntry] {
        let snapshot = currentEntries()
        return Self.relevantHints(for: text, in: snapshot, maxCount: maxCount)
    }

    // MARK: - Deterministic Replacement

    /// Applies case-insensitive, punctuation-aware, word-boundary, longest-match-first replacements.
    ///
    /// Matched spans never overlap and replacements are never re-scanned by subsequent rules.
    public static func apply(to text: String, entries: [VocabularyEntry]) -> String {
        guard !text.isEmpty, !entries.isEmpty else {
            return text
        }

        // Keep only enabled entries with a non-empty trimmed spoken trigger and non-empty replacement.
        let candidates = entries
            .compactMap { entry -> (spoken: String, replacement: String)? in
                guard entry.isEnabled else { return nil }
                let spoken = entry.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !spoken.isEmpty, !entry.replacement.isEmpty else { return nil }
                return (spoken, entry.replacement)
            }
            .sorted { lhs, rhs in
                if lhs.spoken.count != rhs.spoken.count {
                    return lhs.spoken.count > rhs.spoken.count
                }
                return lhs.spoken.lowercased() < rhs.spoken.lowercased()
            }

        guard !candidates.isEmpty else {
            return text
        }

        // Deduplicate by lowercased trigger (first entry in sorted order wins).
        var uniqueCandidates: [(spoken: String, replacement: String)] = []
        uniqueCandidates.reserveCapacity(candidates.count)
        var seenTriggers: Set<String> = []
        for candidate in candidates {
            let key = candidate.spoken.lowercased()
            if seenTriggers.insert(key).inserted {
                uniqueCandidates.append(candidate)
            }
        }

        var accepted: [(range: Range<String.Index>, replacement: String)] = []

        for candidate in uniqueCandidates {
            let triggerStartsWithWordChar = candidate.spoken.first.map(isWordCharacter) ?? false
            let triggerEndsWithWordChar = candidate.spoken.last.map(isWordCharacter) ?? false

            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text.range(
                    of: candidate.spoken,
                    options: [.caseInsensitive],
                    range: searchStart..<text.endIndex
                  ) {
                let leftBoundaryOK: Bool
                if triggerStartsWithWordChar, range.lowerBound > text.startIndex {
                    let prev = text[text.index(before: range.lowerBound)]
                    leftBoundaryOK = !isWordCharacter(prev)
                } else {
                    leftBoundaryOK = true
                }

                let rightBoundaryOK: Bool
                if triggerEndsWithWordChar, range.upperBound < text.endIndex {
                    let next = text[range.upperBound]
                    rightBoundaryOK = !isWordCharacter(next)
                } else {
                    rightBoundaryOK = true
                }

                if leftBoundaryOK, rightBoundaryOK, !overlapsExisting(range, in: accepted) {
                    accepted.append((range: range, replacement: candidate.replacement))
                    searchStart = range.upperBound
                } else {
                    searchStart = text.index(after: range.lowerBound)
                }
            }
        }

        guard !accepted.isEmpty else {
            return text
        }
        return assembleReplacements(in: text, accepted: accepted)
    }

    private static func assembleReplacements(
        in text: String,
        accepted: [(range: Range<String.Index>, replacement: String)]
    ) -> String {
        let sorted = accepted.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var output = String()
        output.reserveCapacity(text.count)
        var cursor = text.startIndex
        for match in sorted {
            output.append(contentsOf: text[cursor..<match.range.lowerBound])
            output.append(match.replacement)
            cursor = match.range.upperBound
        }
        output.append(contentsOf: text[cursor..<text.endIndex])
        return output
    }

    // MARK: - Fuzzy & Phonetic Context Hints

    /// Selects up to `maxCount` enabled `.spelling` entries that match `text` directly,
    /// by token/bigram overlap, edit distance, or phonetic skeleton similarity.
    public static func relevantHints(
        for text: String,
        in entries: [VocabularyEntry],
        maxCount: Int = 12
    ) -> [VocabularyEntry] {
        guard maxCount > 0, !entries.isEmpty else {
            return []
        }

        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return []
        }

        let tokens = extractNormalizedTokens(from: trimmedText)
        let compactText = tokens.joined()
        let ngrams = buildWindowNGrams(from: tokens, maxWindow: 3)
        let ngramSkeletons = Set(ngrams.compactMap { word in
            let skel = phoneticSkeleton(for: word)
            return skel.count >= 3 ? skel : nil
        })

        let lowerText = trimmedText.lowercased()

        var scored: [(entry: VocabularyEntry, score: Int, index: Int)] = []

        for (index, entry) in entries.enumerated() {
            guard entry.isEnabled, entry.kind == .spelling else { continue }
            let replacement = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            let spoken = entry.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !replacement.isEmpty else { continue }

            let score = relevanceScore(
                spoken: spoken,
                replacement: replacement,
                lowerText: lowerText,
                compactText: compactText,
                tokens: tokens,
                ngrams: ngrams,
                ngramSkeletons: ngramSkeletons
            )

            if score > 0 {
                scored.append((entry: entry, score: score, index: index))
            }
        }

        guard !scored.isEmpty else {
            return []
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.index < rhs.index
        }

        var result: [VocabularyEntry] = []
        result.reserveCapacity(min(maxCount, scored.count))
        var seenReplacements: Set<String> = []
        for item in scored {
            let key = item.entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seenReplacements.insert(key).inserted {
                result.append(item.entry)
                if result.count == maxCount {
                    break
                }
            }
        }
        return result
    }

    // MARK: - Persistence Helpers

    private static func readFromDisk(at url: URL) -> [VocabularyEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let wrapped = try? decoder.decode(PersistedVocabularyFile.self, from: data) {
                return wrapped.entries
            }
            return try decoder.decode([VocabularyEntry].self, from: data)
        } catch {
            let timestamp = Int64(Date().timeIntervalSince1970)
            let backupURL = url
                .deletingLastPathComponent()
                .appendingPathComponent("\(url.lastPathComponent).corrupt-\(timestamp)", isDirectory: false)
            logger.error("Corrupt JSON at \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public). Backing up to \(backupURL.lastPathComponent, privacy: .public).")
            try? FileManager.default.moveItem(at: url, to: backupURL)
            return []
        }
    }

    // MARK: - Matching & Scoring Helpers

    private static func isWordCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    private static func overlapsExisting(
        _ range: Range<String.Index>,
        in accepted: [(range: Range<String.Index>, replacement: String)]
    ) -> Bool {
        for existing in accepted {
            if range.lowerBound < existing.range.upperBound && existing.range.lowerBound < range.upperBound {
                return true
            }
        }
        return false
    }

    private static func relevanceScore(
        spoken: String,
        replacement: String,
        lowerText: String,
        compactText: String,
        tokens: [String],
        ngrams: [String],
        ngramSkeletons: Set<String>
    ) -> Int {
        var bestScore = 0
        let probes = [replacement, spoken].filter { !$0.isEmpty }

        for probe in probes {
            let lowerProbe = probe.lowercased()
            if lowerProbe.count >= 3, containsWordBounded(lowerProbe, in: lowerText) {
                bestScore = max(bestScore, 100)
                continue
            }

            let probeTokens = extractNormalizedTokens(from: probe)
            let compactProbe = probeTokens.joined()
            guard compactProbe.count >= 3 else { continue }

            // Direct match with spaces stripped catches split ASR tokens like "dora emon" -> "Doraemon".
            if ngrams.contains(compactProbe) {
                bestScore = max(bestScore, 95)
                continue
            }
            if compactProbe.count >= 5 && compactText.contains(compactProbe) {
                bestScore = max(bestScore, 90)
                continue
            }

            // Token overlap for multi-word entries.
            if probeTokens.count >= 2 {
                let significantProbe = probeTokens.filter { $0.count >= 3 }
                if !significantProbe.isEmpty {
                    let tokenSet = Set(tokens)
                    let matches = significantProbe.filter { tokenSet.contains($0) }.count
                    if matches == significantProbe.count {
                        bestScore = max(bestScore, 88)
                        continue
                    } else if matches > 0 {
                        bestScore = max(bestScore, 55 + matches * 5)
                    }
                }
            }

            // Fuzzy edit-distance match on single tokens and joined n-grams (up to 3 words).
            let maxDistance = allowedEditDistance(forLength: compactProbe.count)
            for candidate in ngrams {
                let lenDiff = abs(candidate.count - compactProbe.count)
                guard lenDiff <= maxDistance else { continue }
                let distance = levenshteinDistance(candidate, compactProbe, limit: maxDistance)
                if distance <= maxDistance {
                    let score = 80 - distance * 12
                    bestScore = max(bestScore, score)
                }
            }

            // Phonetic skeleton match catches "hider" -> "Hyder", "naroo toe" -> "Naruto", "foton" -> "Photon".
            let probeSkeleton = phoneticSkeleton(for: compactProbe)
            if probeSkeleton.count >= 3 && ngramSkeletons.contains(probeSkeleton) {
                bestScore = max(bestScore, 72)
            } else if probeSkeleton.count >= 4 {
                for ngram in ngrams {
                    let candSkeleton = phoneticSkeleton(for: ngram)
                    guard candSkeleton.count >= 3,
                          abs(candSkeleton.count - probeSkeleton.count) <= 1 else {
                        continue
                    }
                    if candSkeleton.first == probeSkeleton.first,
                       levenshteinDistance(candSkeleton, probeSkeleton, limit: 1) <= 1 {
                        bestScore = max(bestScore, 58)
                    }
                }
            }
        }

        return bestScore
    }

    private static func containsWordBounded(_ needle: String, in haystack: String) -> Bool {
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            let leftOK = range.lowerBound == haystack.startIndex || !isWordCharacter(haystack[haystack.index(before: range.lowerBound)])
            let rightOK = range.upperBound == haystack.endIndex || !isWordCharacter(haystack[range.upperBound])
            if leftOK && rightOK {
                return true
            }
            searchStart = haystack.index(after: range.lowerBound)
        }
        return false
    }

    private static func extractNormalizedTokens(from text: String) -> [String] {
        let lower = text.lowercased()
        var tokens: [String] = []
        var current = ""

        for ch in lower {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func buildWindowNGrams(from tokens: [String], maxWindow: Int) -> [String] {
        guard !tokens.isEmpty else { return [] }
        var result: [String] = []
        result.reserveCapacity(tokens.count * maxWindow)

        for i in tokens.indices {
            var combined = ""
            let upper = min(tokens.count, i + maxWindow)
            for j in i..<upper {
                combined.append(tokens[j])
                if combined.count >= 3 {
                    result.append(combined)
                }
            }
        }
        return result
    }

    private static func allowedEditDistance(forLength length: Int) -> Int {
        switch length {
        case 0...4: return 1
        case 5...7: return 2
        default: return 3
        }
    }

    private static func levenshteinDistance(_ lhs: String, _ rhs: String, limit: Int) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a == b { return 0 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        if abs(a.count - b.count) > limit { return limit + 1 }

        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)

        for i in 1...a.count {
            current[0] = i
            var rowMin = current[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                let insertion = current[j - 1] + 1
                let deletion = previous[j] + 1
                let substitution = previous[j - 1] + cost
                let value = min(insertion, min(deletion, substitution))
                current[j] = value
                if value < rowMin {
                    rowMin = value
                }
            }
            if rowMin > limit {
                return limit + 1
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// Computes a lightweight English consonant/phonetic skeleton for catching ASR misspellings.
    static func phoneticSkeleton(for word: String) -> String {
        var normalized = word.lowercased().filter { $0.isLetter }
        guard !normalized.isEmpty else { return "" }

        let digraphs: [(String, String)] = [
            ("ph", "f"),
            ("ck", "k"),
            ("sh", "s"),
            ("ch", "k"),
            ("zh", "j"),
            ("gh", "g"),
            ("qu", "k"),
            ("kn", "n"),
            ("wr", "r"),
            ("wh", "w"),
            ("th", "t"),
            ("dg", "j"),
            ("oo", "u"),
            ("ee", "i"),
            ("ea", "i"),
            ("ie", "i"),
            ("ey", "i")
        ]
        for (pattern, replacement) in digraphs {
            normalized = normalized.replacingOccurrences(of: pattern, with: replacement)
        }

        let mapped: [Character] = normalized.enumerated().compactMap { offset, ch in
            // Keep the leading letter (canonicalized slightly) for strong precision.
            if offset == 0 {
                switch ch {
                case "c": return "k"
                case "v": return "f"
                case "z": return "s"
                case "y": return "i"
                default: return ch
                }
            }
            switch ch {
            case "a", "e", "i", "o", "u", "y", "h", "w":
                return nil
            case "c", "q":
                return "k"
            case "g":
                return "g"
            case "z":
                return "s"
            case "v":
                return "f"
            case "d":
                return "t"
            case "b":
                return "p"
            default:
                return ch
            }
        }

        var deduped = ""
        deduped.reserveCapacity(mapped.count)
        for ch in mapped where deduped.last != ch {
            deduped.append(ch)
        }
        return deduped
    }
}

import Foundation

/// Persisted representation of a single recent dictation entry (text + metadata only; zero audio).
struct PersistedDictationEntry: Codable, Equatable, Sendable {
    let rawText: String
    let finalText: String
    let didApplyCleanup: Bool
    let usedFallback: Bool
    let didApplyContextualAI: Bool
    let outcomeKind: String
    let timestamp: Date

    init(from record: LastDictationRecord) {
        self.rawText = record.rawText
        self.finalText = record.finalText
        self.didApplyCleanup = record.didApplyCleanup
        self.usedFallback = record.usedFallback
        self.didApplyContextualAI = record.didApplyContextualAI
        switch record.outcome {
        case .pasted:
            self.outcomeKind = "pasted"
        case .copiedToClipboard:
            self.outcomeKind = "copied"
        case .failed:
            self.outcomeKind = "failed"
        }
        self.timestamp = record.timestamp
    }

    func toRecord() -> LastDictationRecord {
        let outcome: TextInsertionOutcome
        switch outcomeKind {
        case "copied":
            outcome = .copiedToClipboard(.accessibilityDenied)
        case "failed":
            outcome = .failed(.emptyText)
        default:
            outcome = .pasted
        }
        return LastDictationRecord(
            rawText: rawText,
            finalText: finalText,
            didApplyCleanup: didApplyCleanup,
            usedFallback: usedFallback,
            didApplyContextualAI: didApplyContextualAI,
            outcome: outcome,
            timestamp: timestamp
        )
    }
}

/// Lightweight weekly dictation summary persisted alongside history (counts only; zero audio or raw text).
struct WeeklyDictationStats: Codable, Equatable, Sendable {
    static let baselineWordsPerMinute: Double = 40.0

    var weekStart: Date
    var wordsDictated: Int
    var dictationCount: Int

    /// Estimated minutes saved compared to typing at a 40 WPM baseline.
    var estimatedMinutesSaved: Double {
        guard wordsDictated > 0 else { return 0 }
        return Double(wordsDictated) / Self.baselineWordsPerMinute
    }

    init(
        weekStart: Date = WeeklyDictationStats.startOfWeek(for: Date()),
        wordsDictated: Int = 0,
        dictationCount: Int = 0
    ) {
        self.weekStart = weekStart
        self.wordsDictated = max(0, wordsDictated)
        self.dictationCount = max(0, dictationCount)
    }

    static func startOfWeek(for date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }
}

/// Atomic JSON store persisting up to `maxEntries` (default 50) recent text-only dictations
/// across app launches and quits, plus weekly dictation stats in a sibling `stats.json`.
/// Zero audio data is ever written to disk.
final class HistoryStore: Sendable {
    static let defaultMaxEntries = 50

    let fileURL: URL
    let statsURL: URL
    let maxEntries: Int

    init(
        fileURL: URL? = nil,
        statsURL: URL? = nil,
        maxEntries: Int = HistoryStore.defaultMaxEntries
    ) {
        let resolvedHistoryURL = fileURL ?? Self.defaultHistoryFileURL()
        self.fileURL = resolvedHistoryURL
        self.statsURL = statsURL ?? resolvedHistoryURL
            .deletingLastPathComponent()
            .appendingPathComponent("stats.json", isDirectory: false)
        self.maxEntries = max(1, maxEntries)
    }

    static func defaultHistoryFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Hush", isDirectory: true)
            .appendingPathComponent("history.json", isDirectory: false)
    }

    /// Counts whitespace-separated words in a transcript string.
    static func countWords(in text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// Instance helper for counting words in a transcript string.
    func countWords(in text: String) -> Int {
        Self.countWords(in: text)
    }

    /// Loads persisted recent dictations (newest first), capped to `maxEntries`.
    /// Returns an empty list gracefully if the file does not exist or cannot be decoded.
    func load() -> [LastDictationRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let entries = try decoder.decode([PersistedDictationEntry].self, from: data)
            return entries.prefix(maxEntries).map { $0.toRecord() }
        } catch {
            return []
        }
    }

    /// Atomically persists the provided records (newest first), capped to `maxEntries`.
    @discardableResult
    func save(_ records: [LastDictationRecord]) -> Bool {
        let capped = records.prefix(maxEntries).map(PersistedDictationEntry.init(from:))
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(capped)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Removes the persisted history file if present.
    func clear() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Loads weekly dictation stats, automatically resetting if the calendar week has changed.
    func currentWeeklyStats(asOf date: Date = Date(), calendar: Calendar = .current) -> WeeklyDictationStats {
        let currentWeekStart = WeeklyDictationStats.startOfWeek(for: date, calendar: calendar)
        guard FileManager.default.fileExists(atPath: statsURL.path) else {
            return WeeklyDictationStats(weekStart: currentWeekStart, wordsDictated: 0, dictationCount: 0)
        }
        do {
            let data = try Data(contentsOf: statsURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let stats = try decoder.decode(WeeklyDictationStats.self, from: data)
            if abs(stats.weekStart.timeIntervalSince(currentWeekStart)) < 1.0 {
                return stats
            }
            return WeeklyDictationStats(weekStart: currentWeekStart, wordsDictated: 0, dictationCount: 0)
        } catch {
            return WeeklyDictationStats(weekStart: currentWeekStart, wordsDictated: 0, dictationCount: 0)
        }
    }

    /// Adds a completed dictation's word count to the current week's stats and persists atomically.
    @discardableResult
    func recordDictatedText(_ text: String, at date: Date = Date(), calendar: Calendar = .current) -> WeeklyDictationStats {
        let wordCount = countWords(in: text)
        var stats = currentWeeklyStats(asOf: date, calendar: calendar)
        guard wordCount > 0 else {
            return stats
        }
        stats.wordsDictated += wordCount
        stats.dictationCount += 1
        saveWeeklyStats(stats)
        return stats
    }

    /// Atomically writes weekly stats to `statsURL`.
    @discardableResult
    func saveWeeklyStats(_ stats: WeeklyDictationStats) -> Bool {
        do {
            let directory = statsURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(stats)
            try data.write(to: statsURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Removes the persisted weekly stats file if present.
    func clearWeeklyStats() {
        guard FileManager.default.fileExists(atPath: statsURL.path) else { return }
        try? FileManager.default.removeItem(at: statsURL)
    }
}

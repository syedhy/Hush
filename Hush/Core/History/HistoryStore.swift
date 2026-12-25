import Foundation
import os

/// Persisted representation of a single recent dictation entry.
/// Audio clips are saved optionally in the sibling `recordings/` folder according to `RecordingRetentionPeriod`.
struct PersistedDictationEntry: Codable, Equatable, Sendable {
    let id: UUID?
    let rawText: String
    let finalText: String
    let didApplyCleanup: Bool
    let usedFallback: Bool
    let didApplyContextualAI: Bool
    let outcomeKind: String
    let timestamp: Date
    let isFavorite: Bool?
    let audioFileName: String?
    let audioDuration: TimeInterval?

    init(from record: LastDictationRecord) {
        self.id = record.id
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
        self.isFavorite = record.isFavorite
        self.audioFileName = record.audioFileName
        self.audioDuration = record.audioDuration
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
            id: id ?? UUID(),
            rawText: rawText,
            finalText: finalText,
            didApplyCleanup: didApplyCleanup,
            usedFallback: usedFallback,
            didApplyContextualAI: didApplyContextualAI,
            outcome: outcome,
            timestamp: timestamp,
            isFavorite: isFavorite ?? false,
            audioFileName: audioFileName,
            audioDuration: audioDuration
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

/// Atomic JSON store persisting up to `maxEntries` (default 50) recent dictations
/// across app launches and quits, weekly dictation stats in `stats.json`,
/// and optional 16 kHz mono `.wav` clips in `recordings/`.
final class HistoryStore: Sendable {
    static let defaultMaxEntries = 50
    private static let logger = Logger(subsystem: "com.hyder.Hush", category: "HistoryStore")

    let fileURL: URL
    let statsURL: URL
    let recordingsDirectoryURL: URL
    let maxEntries: Int

    init(
        fileURL: URL? = nil,
        statsURL: URL? = nil,
        recordingsDirectoryURL: URL? = nil,
        maxEntries: Int = HistoryStore.defaultMaxEntries
    ) {
        let resolvedHistoryURL = fileURL ?? Self.defaultHistoryFileURL()
        self.fileURL = resolvedHistoryURL
        self.statsURL = statsURL ?? resolvedHistoryURL
            .deletingLastPathComponent()
            .appendingPathComponent("stats.json", isDirectory: false)
        self.recordingsDirectoryURL = recordingsDirectoryURL ?? resolvedHistoryURL
            .deletingLastPathComponent()
            .appendingPathComponent("recordings", isDirectory: true)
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
    /// Returns an empty list gracefully if the file does not exist or cannot be decoded,
    /// backing up corrupt files so a subsequent save does not silently destroy them.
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
            Self.backupCorruptFile(at: fileURL, reason: error.localizedDescription)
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

    /// Removes the persisted history file if present, and optionally removes all saved audio clips.
    func clear(includeRecordings: Bool = false) {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        if includeRecordings, FileManager.default.fileExists(atPath: recordingsDirectoryURL.path) {
            try? FileManager.default.removeItem(at: recordingsDirectoryURL)
        }
    }

    // MARK: - Audio Recordings (16 kHz Mono PCM WAV)

    func ensureRecordingsDirectoryExists() {
        try? FileManager.default.createDirectory(at: recordingsDirectoryURL, withIntermediateDirectories: true)
    }

    /// Returns `true` when `fileName` is a safe single path component without traversal segments.
    static func isValidRecordingFileName(_ fileName: String) -> Bool {
        guard !fileName.isEmpty,
              !fileName.hasPrefix("."),
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.contains(".."),
              fileName == (fileName as NSString).lastPathComponent else {
            return false
        }
        return true
    }

    func recordingURL(for fileName: String?) -> URL? {
        guard let fileName, Self.isValidRecordingFileName(fileName) else { return nil }
        let url = recordingsDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Saves 16 kHz mono Float32 PCM samples as a compact 16-bit PCM `.wav` file and returns its filename.
    @discardableResult
    func saveRecording(samples: [Float], sampleRate: Double = 16_000, timestamp: Date = Date()) -> String? {
        guard !samples.isEmpty else { return nil }
        ensureRecordingsDirectoryExists()
        let stamp = Int64(timestamp.timeIntervalSince1970 * 1_000)
        let shortID = UUID().uuidString.prefix(8).lowercased()
        let fileName = "hush-\(stamp)-\(shortID).wav"
        let destinationURL = recordingsDirectoryURL.appendingPathComponent(fileName, isDirectory: false)

        guard let wavData = Self.encodePCM16WAV(samples: samples, sampleRate: UInt32(sampleRate.rounded())) else {
            return nil
        }
        do {
            try wavData.write(to: destinationURL, options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    func deleteRecording(named fileName: String?) {
        guard let fileName, Self.isValidRecordingFileName(fileName) else { return }
        let url = recordingsDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Prunes expired non-favorite audio clips based on `retention`, returning updated records.
    func pruneRecordings(
        in records: [LastDictationRecord],
        retention: RecordingRetentionPeriod,
        now: Date = Date()
    ) -> [LastDictationRecord] {
        guard let maxAge = retention.maxAgeSeconds else {
            return records
        }
        var updated = records
        for index in updated.indices {
            let record = updated[index]
            guard !record.isFavorite, let fileName = record.audioFileName else { continue }
            let age = now.timeIntervalSince(record.timestamp)
            if retention == .never || age > maxAge {
                deleteRecording(named: fileName)
                updated[index].audioFileName = nil
            }
        }
        return updated
    }

    /// Encodes mono Float32 samples `[-1, 1]` into a standard RIFF/WAVE 16-bit signed integer PCM buffer.
    static func encodePCM16WAV(samples: [Float], sampleRate: UInt32 = 16_000) -> Data? {
        guard !samples.isEmpty else { return nil }
        let (byteCount, overflow) = samples.count.multipliedReportingOverflow(by: 2)
        guard !overflow, byteCount <= Int(UInt32.max - 36) else { return nil }

        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(byteCount)
        let chunkSize = 36 + dataSize

        var data = Data(capacity: 44 + byteCount)
        func appendASCII(_ s: String) { data.append(contentsOf: s.utf8) }
        func appendU32(_ v: UInt32) { var le = v.littleEndian; Swift.withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; Swift.withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }

        appendASCII("RIFF")
        appendU32(chunkSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendU32(16) // PCM fmt chunk size
        appendU16(1)  // PCM format
        appendU16(numChannels)
        appendU32(sampleRate)
        appendU32(byteRate)
        appendU16(blockAlign)
        appendU16(bitsPerSample)
        appendASCII("data")
        appendU32(dataSize)

        var pcmSamples = [Int16]()
        pcmSamples.reserveCapacity(samples.count)
        for sample in samples {
            let finite = sample.isFinite ? sample : 0
            let clamped = max(-1.0, min(1.0, finite))
            let int16Value = Int16((clamped * 32_767.0).rounded())
            pcmSamples.append(int16Value.littleEndian)
        }
        pcmSamples.withUnsafeBytes { rawBuffer in
            data.append(contentsOf: rawBuffer)
        }
        return data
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
            Self.backupCorruptFile(at: statsURL, reason: error.localizedDescription)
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

    private static func backupCorruptFile(at url: URL, reason: String) {
        let timestamp = Int64(Date().timeIntervalSince1970)
        let backupURL = url
            .deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).corrupt-\(timestamp)", isDirectory: false)
        logger.error("Corrupt JSON at \(url.lastPathComponent, privacy: .public): \(reason, privacy: .public). Backing up to \(backupURL.lastPathComponent, privacy: .public).")
        try? FileManager.default.moveItem(at: url, to: backupURL)
    }
}

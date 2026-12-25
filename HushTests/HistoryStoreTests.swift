import Foundation
import XCTest
@testable import Hush

final class HistoryStoreTests: XCTestCase {
    private func makeTempURL() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HushHistoryTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir.appendingPathComponent("history.json", isDirectory: false)
    }

    func testLoadReturnsEmptyWhenFileMissing() {
        let store = HistoryStore(fileURL: makeTempURL())
        XCTAssertTrue(store.load().isEmpty)
    }

    func testSaveAndReloadPreservesOrderAndTextAcrossInstances() {
        let url = makeTempURL()
        let writer = HistoryStore(fileURL: url, maxEntries: 50)
        let first = LastDictationRecord(
            rawText: "um hello world",
            finalText: "Hello world.",
            didApplyCleanup: true,
            usedFallback: false,
            didApplyContextualAI: true,
            outcome: .pasted,
            timestamp: Date(timeIntervalSince1970: 1_700_000_010)
        )
        let second = LastDictationRecord(
            rawText: "testing copy",
            finalText: "Testing copy.",
            didApplyCleanup: true,
            usedFallback: false,
            didApplyContextualAI: false,
            outcome: .copiedToClipboard(.accessibilityDenied),
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )

        XCTAssertTrue(writer.save([first, second]))

        let reader = HistoryStore(fileURL: url, maxEntries: 50)
        let loaded = reader.load()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].finalText, "Hello world.")
        XCTAssertEqual(loaded[0].rawText, "um hello world")
        XCTAssertEqual(loaded[0].didApplyContextualAI, true)
        XCTAssertEqual(loaded[0].outcome, .pasted)
        XCTAssertEqual(loaded[1].finalText, "Testing copy.")
        XCTAssertEqual(loaded[1].outcome, .copiedToClipboard(.accessibilityDenied))
    }

    func testSaveCapsAtMaxEntriesAndStoresZeroAudioFiles() {
        let url = makeTempURL()
        let store = HistoryStore(fileURL: url, maxEntries: 50)
        let records = (1...65).reversed().map { i in
            LastDictationRecord(
                rawText: "raw \(i)",
                finalText: "Final \(i).",
                didApplyCleanup: false,
                usedFallback: false,
                outcome: .pasted,
                timestamp: Date(timeIntervalSince1970: TimeInterval(i))
            )
        }

        XCTAssertTrue(store.save(Array(records)))
        let loaded = store.load()
        XCTAssertEqual(loaded.count, 50)
        XCTAssertEqual(loaded.first?.finalText, "Final 65.")
        XCTAssertEqual(loaded.last?.finalText, "Final 16.")

        let files = (try? FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(),
            includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertEqual(files.map(\.lastPathComponent), ["history.json"])
    }

    func testClearRemovesPersistedFileAndCorruptFileRecoversCleanly() throws {
        let url = makeTempURL()
        let store = HistoryStore(fileURL: url)
        try Data("not valid json {{{".utf8).write(to: url)
        XCTAssertTrue(store.load().isEmpty)

        let record = LastDictationRecord(
            rawText: "hi",
            finalText: "Hi.",
            didApplyCleanup: false,
            usedFallback: false,
            outcome: .pasted,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertTrue(store.save([record]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        store.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(store.load().isEmpty)
    }

    @MainActor
    func testAppStatePersistsRecentDictationsAcrossRestart() {
        let url = makeTempURL()
        let suiteName = "com.hyder.HushTests.HistoryRestart.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let session1 = AppState(
            historyStore: HistoryStore(fileURL: url, maxEntries: 50),
            userDefaults: defaults
        )
        session1.recordCompleted(LastDictationRecord(
            rawText: "saved note",
            finalText: "Saved note.",
            didApplyCleanup: true,
            usedFallback: false,
            outcome: .pasted,
            timestamp: Date(timeIntervalSince1970: 1_700_000_100)
        ))
        session1.flushHistory()

        let session2 = AppState(
            historyStore: HistoryStore(fileURL: url, maxEntries: 50),
            userDefaults: defaults
        )
        XCTAssertEqual(session2.recentDictations.count, 1)
        XCTAssertEqual(session2.recentDictations.first?.finalText, "Saved note.")
        XCTAssertEqual(session2.lastDictation?.finalText, "Saved note.")

        session2.clearRecentDictations()
        let session3 = AppState(
            historyStore: HistoryStore(fileURL: url, maxEntries: 50),
            userDefaults: defaults
        )
        XCTAssertTrue(session3.recentDictations.isEmpty)
        XCTAssertNil(session3.lastDictation)
    }

    func testWeeklyDictationStatsCountsPersistsAndResetsOnNewWeek() {
        let historyURL = makeTempURL()
        let statsURL = historyURL.deletingLastPathComponent().appendingPathComponent("stats.json")
        let store = HistoryStore(fileURL: historyURL, statsURL: statsURL)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2 // Monday

        let week1Monday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10))!
        let week1Wednesday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 15))!
        let week2Monday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 9))!

        XCTAssertEqual(store.countWords(in: "  hello   world\nfrom   Hush  "), 4)
        XCTAssertEqual(store.currentWeeklyStats(asOf: week1Monday, calendar: calendar).wordsDictated, 0)
        XCTAssertEqual(store.currentWeeklyStats(asOf: week1Monday, calendar: calendar).estimatedMinutesSaved, 0)

        let afterFirst = store.recordDictatedText(
            String(repeating: "word ", count: 40),
            at: week1Monday,
            calendar: calendar
        )
        XCTAssertEqual(afterFirst.wordsDictated, 40)
        XCTAssertEqual(afterFirst.dictationCount, 1)
        XCTAssertEqual(afterFirst.estimatedMinutesSaved, 1.0, accuracy: 0.0001)

        let afterSecond = store.recordDictatedText(
            String(repeating: "note ", count: 20),
            at: week1Wednesday,
            calendar: calendar
        )
        XCTAssertEqual(afterSecond.wordsDictated, 60)
        XCTAssertEqual(afterSecond.dictationCount, 2)
        XCTAssertEqual(afterSecond.estimatedMinutesSaved, 1.5, accuracy: 0.0001)

        // Reloading from disk preserves current week's stats.
        let reloaded = HistoryStore(fileURL: historyURL, statsURL: statsURL)
        let persistedWeek1 = reloaded.currentWeeklyStats(asOf: week1Wednesday, calendar: calendar)
        XCTAssertEqual(persistedWeek1.wordsDictated, 60)
        XCTAssertEqual(persistedWeek1.dictationCount, 2)

        // Crossing into the next calendar week resets automatically.
        let week2Stats = reloaded.currentWeeklyStats(asOf: week2Monday, calendar: calendar)
        XCTAssertEqual(week2Stats.wordsDictated, 0)
        XCTAssertEqual(week2Stats.dictationCount, 0)
        XCTAssertEqual(week2Stats.estimatedMinutesSaved, 0)

        let afterWeek2 = reloaded.recordDictatedText("fresh week start", at: week2Monday, calendar: calendar)
        XCTAssertEqual(afterWeek2.wordsDictated, 3)
        XCTAssertEqual(afterWeek2.dictationCount, 1)
    }

    func testCorruptHistoryFileIsBackedUpWithCorruptSuffix() throws {
        let url = makeTempURL()
        let store = HistoryStore(fileURL: url)
        try Data("{corrupt json".utf8).write(to: url)

        XCTAssertTrue(store.load().isEmpty)

        let dir = url.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil
        ))?.map(\.lastPathComponent) ?? []
        XCTAssertTrue(
            files.contains { $0.hasPrefix("history.json.corrupt-") },
            "Expected corrupt backup file in \(files)"
        )
    }

    func testDeleteRecordingRejectsPathTraversalAttempts() throws {
        let historyURL = makeTempURL()
        let dir = historyURL.deletingLastPathComponent()
        let recordingsDir = dir.appendingPathComponent("recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)

        let outsideFile = dir.appendingPathComponent("secret.wav")
        try Data("keep".utf8).write(to: outsideFile)

        let store = HistoryStore(fileURL: historyURL, recordingsDirectoryURL: recordingsDir)
        store.deleteRecording(named: "../secret.wav")
        store.deleteRecording(named: "nested/secret.wav")
        store.deleteRecording(named: "..")
        store.deleteRecording(named: "/")

        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
        XCTAssertNil(store.recordingURL(for: "../secret.wav"))
        XCTAssertNil(store.recordingURL(for: "nested/secret.wav"))
    }

    func testEncodePCM16WAVClampsNaNToZero() throws {
        let samples: [Float] = [Float.nan, 0.0, 1.0, -1.0, Float.infinity, -Float.infinity]
        let wav = try XCTUnwrap(HistoryStore.encodePCM16WAV(samples: samples, sampleRate: 16_000))
        XCTAssertEqual(wav.count, 44 + samples.count * 2)

        func readSample(_ index: Int) -> Int16 {
            wav.withUnsafeBytes { bytes in
                bytes.loadUnaligned(fromByteOffset: 44 + index * 2, as: Int16.self).littleEndian
            }
        }

        XCTAssertEqual(readSample(0), 0, "NaN must clamp to 0 rather than +32767")
        XCTAssertEqual(readSample(1), 0)
        XCTAssertEqual(readSample(2), Int16.max)
        XCTAssertEqual(readSample(3), -Int16.max)
        XCTAssertEqual(readSample(4), 0, "+Infinity non-finite must clamp to 0")
        XCTAssertEqual(readSample(5), 0, "-Infinity non-finite must clamp to 0")
    }
}

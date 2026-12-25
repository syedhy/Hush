import AVFoundation
import CryptoKit
import Foundation
import os
import UniformTypeIdentifiers
import XCTest
@testable import Hush

private actor MockSpeechEngine: SpeechEngine {
    nonisolated let modelInfo = SpeechModelInfo(
        id: "mock-speech",
        displayName: "Mock Speech",
        version: "1.0.0",
        license: "MIT",
        languagesSummary: "English",
        approximateSizeBytes: 1_024
    )

    private(set) var state: SpeechEngineState = .unloaded
    var stubbedText: String = "Hello world."
    var shouldThrowOnTranscribe: SpeechEngineError?

    func loadModels(asrDirectory: URL, vadModelDirectory: URL) async throws {
        state = .loading
        state = .ready(modelInfo)
    }

    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResult {
        guard case .ready = state else {
            throw SpeechEngineError.notLoaded
        }
        if let error = shouldThrowOnTranscribe {
            throw error
        }
        let duration = Double(request.samples.count) / request.sampleRate
        return TranscriptionResult(
            text: stubbedText,
            audioDuration: duration,
            inferenceDuration: 0.01,
            rtfx: Float(duration / 0.01),
            vadTrimmedDuration: duration,
            speechDetected: true
        )
    }

    func unload() async {
        state = .unloaded
    }
}

final class SpeechEngineTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HushSpeechEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - ModelManifest Completeness

    func testParakeetUltraManifestCompleteness() {
        let manifest = ModelManifest.parakeetUltra
        XCTAssertEqual(manifest.id, "parakeet-ultra-coreml")
        XCTAssertEqual(manifest.repository, "FluidInference/parakeet-ultra-coreml")
        XCTAssertEqual(manifest.revision, "95eaa59a39d4394f047a4dc5cce480388a60d1b6")
        XCTAssertEqual(manifest.files.count, 18)
        XCTAssertEqual(
            manifest.requiredCompiledBundles,
            ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc"]
        )

        let expectedTotalBytes: Int64 =
            243 + 486 + 2_841 + 28_181 + 491_072 +
            243 + 514 + 1_002_653 + 594_211_328 +
            243 + 560 + 13_110 + 23_604_992 +
            243 + 592 + 11_777 + 12_642_764 +
            151_122
        XCTAssertEqual(manifest.totalSizeBytes, expectedTotalBytes)
        XCTAssertEqual(manifest.totalSizeBytes, 632_162_964)

        let vocab = manifest.files.first { $0.relativePath == "parakeet_vocab.json" }
        XCTAssertNotNil(vocab)
        if let vocab {
            XCTAssertEqual(
                manifest.downloadURL(for: vocab).absoluteString,
                "https://huggingface.co/FluidInference/parakeet-ultra-coreml/resolve/95eaa59a39d4394f047a4dc5cce480388a60d1b6/parakeet_vocab.json"
            )
        }
    }

    func testSileroVADManifestCompleteness() {
        let manifest = ModelManifest.sileroVAD
        XCTAssertEqual(manifest.id, "silero-vad-coreml")
        XCTAssertEqual(manifest.repository, "FluidInference/silero-vad-coreml")
        XCTAssertEqual(manifest.revision, "b419383c55c110e2c9271fa6ee0ea83d03c70d96")
        XCTAssertEqual(manifest.files.count, 5)
        XCTAssertEqual(manifest.requiredCompiledBundles, ["silero-vad-unified-256ms-v6.2.1.mlmodelc"])

        let expectedTotalBytes: Int64 = 243 + 625 + 3_335 + 176_918 + 882_304
        XCTAssertEqual(manifest.totalSizeBytes, expectedTotalBytes)
        XCTAssertEqual(manifest.totalSizeBytes, 1_063_425)
    }

    // MARK: - SpeechEngine Protocol & Mock

    func testMockSpeechEngineLifecycleAndErrorHandling() async throws {
        let engine = MockSpeechEngine()
        let initialState = await engine.state
        XCTAssertEqual(initialState, .unloaded)

        let request = TranscriptionRequest(samples: [Float](repeating: 0.1, count: 16_000))
        do {
            _ = try await engine.transcribe(request)
            XCTFail("Expected SpeechEngineError.notLoaded")
        } catch let error as SpeechEngineError {
            XCTAssertEqual(error, .notLoaded)
        }

        try await engine.loadModels(asrDirectory: tempRoot, vadModelDirectory: tempRoot)
        let readyState = await engine.state
        XCTAssertEqual(readyState, .ready(engine.modelInfo))

        let result = try await engine.transcribe(request)
        XCTAssertEqual(result.text, "Hello world.")
        XCTAssertTrue(result.speechDetected)
        XCTAssertEqual(result.audioDuration, 1.0, accuracy: 0.001)

        // Default SpeechEngine protocol extension forwards transcribePartial to transcribe.
        let partialResult = try await engine.transcribePartial(request)
        XCTAssertEqual(partialResult.text, "Hello world.")
        XCTAssertTrue(partialResult.speechDetected)

        await engine.unload()
        let unloadedState = await engine.state
        XCTAssertEqual(unloadedState, .unloaded)
    }

    func testFluidAudioSpeechEngineVADThresholdAndSpeechGateFallback() {
        XCTAssertEqual(FluidAudioSpeechEngine.vadThreshold, 0.28, accuracy: 1e-6)
        XCTAssertEqual(FluidAudioSpeechEngine.minimumRMS, 0.0005, accuracy: 1e-6)

        // Chunk at exact 0.28 VAD threshold passes gating.
        let vadHit = FluidAudioSpeechEngine.evaluateSpeechGate(
            sampleCount: 16_000,
            rms: 0.001,
            vadProbabilities: [(false, 0.10), (false, 0.28), (false, 0.05)]
        )
        XCTAssertEqual(vadHit.sampleRange, 0..<15_392)
        XCTAssertFalse(vadHit.usedFallback)

        // Quiet/Bluetooth speech below 0.28 VAD threshold still decodes via Parakeet when samples >= 6_400 and rms >= 0.0012.
        let fallbackDecision = FluidAudioSpeechEngine.evaluateSpeechGate(
            sampleCount: 6_400,
            rms: 0.0012,
            vadProbabilities: [(false, 0.18), (false, 0.22)]
        )
        XCTAssertEqual(fallbackDecision.sampleRange, 0..<6_400)
        XCTAssertTrue(fallbackDecision.usedFallback)

        // Too-short or ultra-quiet buffer below both VAD and fallback thresholds is rejected.
        let tooShortForFallback = FluidAudioSpeechEngine.evaluateSpeechGate(
            sampleCount: 6_399,
            rms: 0.005,
            vadProbabilities: [(false, 0.18)]
        )
        XCTAssertNil(tooShortForFallback.sampleRange)

        let tooQuietForFallback = FluidAudioSpeechEngine.evaluateSpeechGate(
            sampleCount: 16_000,
            rms: 0.0011,
            vadProbabilities: [(false, 0.18), (false, 0.20)]
        )
        XCTAssertNil(tooQuietForFallback.sampleRange)
    }

    func testFluidAudioSpeechEngineTranscribePartialUnloadedReturnsEmptyWithoutFailingState() async throws {
        let engine = FluidAudioSpeechEngine()
        let request = TranscriptionRequest(samples: [Float](repeating: 0.1, count: 16_000))

        let result = try await engine.transcribePartial(request)
        XCTAssertFalse(result.speechDetected)
        XCTAssertEqual(result.text, "")

        let state = await engine.state
        XCTAssertEqual(state, .unloaded)
    }

    // MARK: - FluidAudioSpeechEngine Unloaded-State & Missing-Files Guards

    func testFluidAudioSpeechEngineThrowsWhenUnloaded() async {
        let engine = FluidAudioSpeechEngine()
        let state = await engine.state
        XCTAssertEqual(state, .unloaded)

        let request = TranscriptionRequest(samples: [Float](repeating: 0.1, count: 16_000))
        do {
            _ = try await engine.transcribe(request)
            XCTFail("Expected SpeechEngineError.notLoaded")
        } catch let error as SpeechEngineError {
            XCTAssertEqual(error, .notLoaded)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        await engine.unload()
        let postUnloadState = await engine.state
        XCTAssertEqual(postUnloadState, .unloaded)
    }

    func testFluidAudioSpeechEngineFailsCleanlyOnMissingModelDirectories() async {
        let engine = FluidAudioSpeechEngine()
        let missingASR = tempRoot.appendingPathComponent("missing-asr", isDirectory: true)
        let missingVAD = tempRoot.appendingPathComponent("missing-vad", isDirectory: true)

        do {
            try await engine.loadModels(asrDirectory: missingASR, vadModelDirectory: missingVAD)
            XCTFail("Expected SpeechEngineError.modelFilesMissing")
        } catch let error as SpeechEngineError {
            if case .modelFilesMissing = error {
                // Expected
            } else {
                XCTFail("Expected .modelFilesMissing, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let state = await engine.state
        if case .failed = state {
            // Expected
        } else {
            XCTFail("Expected .failed state, got \(state)")
        }
    }

    // MARK: - ModelManager Structural Validation & Checksums

    func testValidateCompiledModelBundlePassesForValidBundle() throws {
        let bundleURL = tempRoot.appendingPathComponent("Encoder.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try Data([0x01, 0x02, 0x03]).write(to: bundleURL.appendingPathComponent("coremldata.bin"))
        try Data("program(1.3) {\n  func main() {}\n}\n".utf8)
            .write(to: bundleURL.appendingPathComponent("model.mil"))

        XCTAssertNoThrow(try ModelManager.validateCompiledModelBundle(at: bundleURL))
    }

    func testValidateCompiledModelBundleRejectsMissingCoreMLData() throws {
        let bundleURL = tempRoot.appendingPathComponent("Decoder.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try Data("program(1.3) {}\n".utf8).write(to: bundleURL.appendingPathComponent("model.mil"))

        XCTAssertThrowsError(try ModelManager.validateCompiledModelBundle(at: bundleURL)) { error in
            guard case ModelManagerError.invalidCompiledBundle("Decoder.mlmodelc", _) = error else {
                XCTFail("Expected .invalidCompiledBundle, got \(error)")
                return
            }
        }
    }

    func testValidateCompiledModelBundleRejectsTruncatedModelMIL() throws {
        let bundleURL = tempRoot.appendingPathComponent("Preprocessor.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try Data([0xAA, 0xBB]).write(to: bundleURL.appendingPathComponent("coremldata.bin"))
        try Data("program(1.3) {\n  func main() {\n".utf8)
            .write(to: bundleURL.appendingPathComponent("model.mil"))

        XCTAssertThrowsError(try ModelManager.validateCompiledModelBundle(at: bundleURL)) { error in
            guard case ModelManagerError.invalidCompiledBundle("Preprocessor.mlmodelc", _) = error else {
                XCTFail("Expected .invalidCompiledBundle, got \(error)")
                return
            }
        }
    }

    func testValidateCompiledModelBundleRejectsLeftoverPartialFile() throws {
        let bundleURL = tempRoot.appendingPathComponent("JointDecisionv3.mlmodelc", isDirectory: true)
        let weightsURL = bundleURL.appendingPathComponent("weights", isDirectory: true)
        try FileManager.default.createDirectory(at: weightsURL, withIntermediateDirectories: true)
        try Data([0x01]).write(to: bundleURL.appendingPathComponent("coremldata.bin"))
        try Data("program(1.3) {}\n".utf8).write(to: bundleURL.appendingPathComponent("model.mil"))
        try Data([0x00]).write(to: weightsURL.appendingPathComponent("weight.bin.partial"))

        XCTAssertThrowsError(try ModelManager.validateCompiledModelBundle(at: bundleURL)) { error in
            guard case ModelManagerError.invalidCompiledBundle("JointDecisionv3.mlmodelc", _) = error else {
                XCTFail("Expected .invalidCompiledBundle, got \(error)")
                return
            }
        }
    }

    func testVerifyFileChecksumSHA256AndGitBlobSHA1() throws {
        let sampleData = Data("hush-model-check".utf8)
        let fileURL = tempRoot.appendingPathComponent("sample.bin")
        try sampleData.write(to: fileURL)

        let sha256Hex = SHA256.hash(data: sampleData).map { String(format: "%02x", $0) }.joined()
        XCTAssertNoThrow(
            try ModelManager.verifyFileChecksum(
                at: fileURL,
                expectedSize: Int64(sampleData.count),
                checksum: .sha256(sha256Hex)
            )
        )

        var gitHasher = Insecure.SHA1()
        gitHasher.update(data: Data("blob \(sampleData.count)\0".utf8))
        gitHasher.update(data: sampleData)
        let gitSHA1Hex = gitHasher.finalize().map { String(format: "%02x", $0) }.joined()
        XCTAssertNoThrow(
            try ModelManager.verifyFileChecksum(
                at: fileURL,
                expectedSize: Int64(sampleData.count),
                checksum: .gitBlobSHA1(gitSHA1Hex)
            )
        )

        XCTAssertThrowsError(
            try ModelManager.verifyFileChecksum(
                at: fileURL,
                expectedSize: Int64(sampleData.count),
                checksum: .sha256(String(repeating: "0", count: 64))
            )
        )
    }

    func testPrepareModelsRootDirectorySetsBackupExclusion() throws {
        let modelsRoot = tempRoot.appendingPathComponent("Models", isDirectory: true)
        try ModelManager.prepareModelsRootDirectory(at: modelsRoot)
        let values = try modelsRoot.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    // MARK: - Multi-Model Catalog, Selection & Persistence

    func testAllCatalogManifestsIntegrityAndFriendlyMetadata() {
        let choices = ASRModelChoice.allChoices
        XCTAssertEqual(choices.count, 6)
        XCTAssertEqual(Set(choices.map(\.id)).count, choices.count)
        XCTAssertEqual(ASRModelChoice.defaultChoice.id, "parakeet-ultra-coreml")

        for choice in choices {
            XCTAssertFalse(choice.displayName.isEmpty)
            XCTAssertFalse(choice.technicalName.isEmpty)
            XCTAssertFalse(choice.shortDescription.isEmpty)
            XCTAssertFalse(choice.languagesSummary.isEmpty)
            XCTAssertFalse(choice.badge.isEmpty)
            XCTAssertGreaterThan(choice.sizeBytes, 100_000_000)
            XCTAssertFalse(choice.manifest.revision.isEmpty)
            XCTAssertFalse(choice.manifest.files.isEmpty)
            XCTAssertFalse(choice.manifest.requiredCompiledBundles.isEmpty)
            XCTAssertTrue(choice.manifest.files.contains { $0.relativePath == "parakeet_vocab.json" })
        }

        XCTAssertEqual(ModelManifest.phonon25.totalSizeBytes, 358_129_436)
        XCTAssertEqual(ModelManifest.phonon25.files.count, 18)
        XCTAssertEqual(ModelManifest.parakeetV2.totalSizeBytes, 464_413_247)
        XCTAssertEqual(ModelManifest.parakeetV2.files.count, 21)
        XCTAssertEqual(ModelManifest.parakeetV3.totalSizeBytes, 483_105_645)
        XCTAssertEqual(ModelManifest.parakeetV3.files.count, 21)
        XCTAssertEqual(ModelManifest.parakeetRedux.totalSizeBytes, 220_304_193)
        XCTAssertEqual(ModelManifest.parakeetRedux.files.count, 18)
        XCTAssertEqual(ModelManifest.parakeetTdtCtc110m.totalSizeBytes, 227_466_209)
        XCTAssertEqual(ModelManifest.parakeetTdtCtc110m.files.count, 16)
        XCTAssertEqual(ASRModelChoice.compactMultilingual.minimumMacOSMajorVersion, 15)
    }

    func testRecommendedModelIDMatchesMemoryAndOS() {
        let sixteenGiB: UInt64 = 16 * 1_073_741_824
        let eightGiB: UInt64 = 8 * 1_073_741_824

        XCTAssertEqual(
            ASRModelChoice.recommendedModelID(physicalMemoryBytes: sixteenGiB, macOSMajorVersion: 14),
            ModelManifest.parakeetUltra.id
        )
        XCTAssertEqual(
            ASRModelChoice.recommendedModelID(physicalMemoryBytes: sixteenGiB, macOSMajorVersion: 15),
            ModelManifest.parakeetUltra.id
        )
        XCTAssertEqual(
            ASRModelChoice.recommendedModelID(physicalMemoryBytes: eightGiB, macOSMajorVersion: 15),
            ModelManifest.parakeetRedux.id
        )
        XCTAssertEqual(
            ASRModelChoice.recommendedModelID(physicalMemoryBytes: eightGiB, macOSMajorVersion: 14),
            ModelManifest.parakeetV2.id
        )
    }

    @MainActor
    func testModelManagerSelectionPersistenceAndDeleteGuards() throws {
        let suiteName = "HushModelManagerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let modelsRoot = tempRoot.appendingPathComponent("CatalogModels", isDirectory: true)
        let manager = ModelManager(modelsRootDirectory: modelsRoot, userDefaults: defaults)

        XCTAssertEqual(manager.selectedModelID, ModelManifest.parakeetUltra.id)
        XCTAssertTrue(manager.installedModelIDs.isEmpty)

        // Unknown model ID throws cleanly.
        XCTAssertThrowsError(try manager.selectModel("nonexistent-model")) { error in
            XCTAssertEqual(error as? ModelManagerError, .unknownModel(id: "nonexistent-model"))
        }

        // Switching persists across new ModelManager instances.
        try manager.selectModel(ModelManifest.parakeetV2.id)
        XCTAssertEqual(manager.selectedModelID, ModelManifest.parakeetV2.id)
        XCTAssertEqual(manager.asrManifest.id, ModelManifest.parakeetV2.id)

        let reloaded = ModelManager(modelsRootDirectory: modelsRoot, userDefaults: defaults)
        XCTAssertEqual(reloaded.selectedModelID, ModelManifest.parakeetV2.id)

        // Cannot delete active model.
        XCTAssertThrowsError(try reloaded.deleteModel(ModelManifest.parakeetV2.id)) { error in
            XCTAssertEqual(error as? ModelManagerError, .cannotDeleteActiveModel(id: ModelManifest.parakeetV2.id))
        }

        // Deleting a non-active model removes its directory without touching the active selection.
        let otherModelRoot = modelsRoot.appendingPathComponent(ModelManifest.parakeetV3.id, isDirectory: true)
        try FileManager.default.createDirectory(at: otherModelRoot, withIntermediateDirectories: true)
        let dummyFile = otherModelRoot.appendingPathComponent("marker.txt")
        try Data("ok".utf8).write(to: dummyFile)

        try reloaded.deleteModel(ModelManifest.parakeetV3.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: otherModelRoot.path))
        XCTAssertEqual(reloaded.selectedModelID, ModelManifest.parakeetV2.id)
    }

    func testFluidAudioSpeechEngineModelVersionMapping() {
        XCTAssertEqual(FluidAudioSpeechEngine.asrModelVersion(for: ModelManifest.parakeetUltra.id), .ultra)
        XCTAssertEqual(FluidAudioSpeechEngine.asrModelVersion(for: ModelManifest.phonon25.id), .phonon25)
        XCTAssertEqual(FluidAudioSpeechEngine.asrModelVersion(for: ModelManifest.parakeetV2.id), .v2)
        XCTAssertEqual(FluidAudioSpeechEngine.asrModelVersion(for: ModelManifest.parakeetV3.id), .v3)
        XCTAssertEqual(FluidAudioSpeechEngine.asrModelVersion(for: ModelManifest.parakeetRedux.id), .redux)
        XCTAssertEqual(FluidAudioSpeechEngine.asrModelVersion(for: ModelManifest.parakeetTdtCtc110m.id), .tdtCtc110m)
        XCTAssertEqual(FluidAudioSpeechEngine.asrModelVersion(for: ModelManifest.parakeetTdtCtc110m.id).decoderLayers, 1)
        XCTAssertEqual(FluidAudioSpeechEngine.asrModelVersion(for: ModelManifest.parakeetUltra.id).decoderLayers, 2)

        let inferredURL = URL(fileURLWithPath: "/tmp/Models/parakeet-tdt-0.6b-v2-coreml/abc123")
        XCTAssertEqual(FluidAudioSpeechEngine.inferModelID(from: inferredURL), ModelManifest.parakeetV2.id)
    }

    func testPlanLongFormChunksScoresTrailingOpenSilenceGapSpanningMaxCut() {
        let sr = 16_000
        let sampleCount = sr * 60 // 60 s > 40 s max chunk
        // Place silence starting at 32 s and staying open past maxCut (40 s).
        // With the open-gap scoring fix, the cut uses the last in-window sample (36 s),
        // scoring the open 32..36 s gap and cutting cleanly at its 34 s midpoint.
        let vadEntries: [(offsetSample: Int, probability: Float)] = [
            (sr * 20, 0.9),
            (sr * 30, 0.9),
            (sr * 32, 0.05),
            (sr * 36, 0.02),
            (sr * 41, 0.01)
        ]

        let chunks = FluidAudioSpeechEngine.planLongFormChunks(
            sampleCount: sampleCount,
            vadProbabilities: vadEntries
        )

        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].lowerBound, 0)
        XCTAssertEqual(chunks[0].upperBound, sr * 34)
        XCTAssertEqual(chunks[1].lowerBound, sr * 34)
        XCTAssertEqual(chunks[1].upperBound, sampleCount)
    }

    // MARK: - AudioFileTranscriber

    func testAudioFileTranscriberSupportedTypesAndValidation() async {
        XCTAssertTrue(AudioFileTranscriber.supportedExtensions.contains("m4a"))
        XCTAssertTrue(AudioFileTranscriber.supportedExtensions.contains("wav"))
        XCTAssertTrue(AudioFileTranscriber.supportedExtensions.contains("mp3"))
        XCTAssertTrue(AudioFileTranscriber.supportedExtensions.contains("flac"))
        XCTAssertTrue(AudioFileTranscriber.supportedExtensions.contains("ogg"))
        XCTAssertTrue(AudioFileTranscriber.supportedContentTypes.contains(.mpeg4Audio))
        XCTAssertTrue(AudioFileTranscriber.supportedContentTypes.contains(.wav))
        XCTAssertTrue(AudioFileTranscriber.isSupportedFileURL(URL(fileURLWithPath: "/tmp/memo.m4a")))
        XCTAssertFalse(AudioFileTranscriber.isSupportedFileURL(URL(fileURLWithPath: "/tmp/notes.pdf")))

        let unsupportedFile = tempRoot.appendingPathComponent("notes.txt")
        try? Data("not audio".utf8).write(to: unsupportedFile)
        do {
            _ = try await AudioFileTranscriber.decodeAudioFile(at: unsupportedFile)
            XCTFail("Expected .unsupportedFormat")
        } catch let error as AudioFileTranscriberError {
            XCTAssertEqual(error, .unsupportedFormat("txt"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let missingFile = tempRoot.appendingPathComponent("missing.wav")
        do {
            _ = try await AudioFileTranscriber.decodeAudioFile(at: missingFile)
            XCTFail("Expected .fileUnreadable")
        } catch let error as AudioFileTranscriberError {
            if case .fileUnreadable = error {
                // Expected
            } else {
                XCTFail("Expected .fileUnreadable, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testAudioFileTranscriberDecodesWavResampledWithoutTruncation() async throws {
        // 48 kHz stereo, 2.0 seconds => 96,000 source frames => 32,000 16 kHz mono samples (> 4,096 frames).
        let wavURL = tempRoot.appendingPathComponent("fixture_48k_stereo.wav")
        defer { try? FileManager.default.removeItem(at: wavURL) }
        try writeSineFixtureWAV(to: wavURL, sampleRate: 48_000, channels: 2, duration: 2.0, amplitude: 0.25)

        let decoded = try await AudioFileTranscriber.decodeAudioFile(at: wavURL)
        XCTAssertEqual(decoded.sampleRate, 16_000, accuracy: 0.1)
        XCTAssertEqual(decoded.duration, 2.0, accuracy: 0.05)
        XCTAssertGreaterThan(decoded.samples.count, 31_000)
        XCTAssertLessThan(decoded.samples.count, 33_000)
        XCTAssertGreaterThan(decoded.rms, 0.05)
    }

    func testAudioFileTranscriberDecodes16kHzMonoWavFastPathExactCount() async throws {
        // 16 kHz mono Float32, 1.5 seconds => exact 24,000 samples (> 4,096 frames).
        let wavURL = tempRoot.appendingPathComponent("fixture_16k_mono.wav")
        defer { try? FileManager.default.removeItem(at: wavURL) }
        try writeSineFixtureWAV(to: wavURL, sampleRate: 16_000, channels: 1, duration: 1.5, amplitude: 0.2)

        let decoded = try await AudioFileTranscriber.decodeAudioFile(at: wavURL)
        XCTAssertEqual(decoded.samples.count, 24_000)
        XCTAssertEqual(decoded.duration, 1.5, accuracy: 0.001)
        XCTAssertGreaterThan(decoded.rms, 0.1)
    }

    func testAudioFileTranscriberDecodesM4AWithoutTruncation() async throws {
        // 44.1 kHz AAC .m4a, 2.0 seconds => ~32,000 16 kHz mono samples (> 4,096 frames).
        let m4aURL = tempRoot.appendingPathComponent("fixture_44k.m4a")
        defer { try? FileManager.default.removeItem(at: m4aURL) }
        try writeSineFixtureM4A(to: m4aURL, sampleRate: 44_100, channels: 1, duration: 2.0, amplitude: 0.25)

        let decoded = try await AudioFileTranscriber.decodeAudioFile(at: m4aURL)
        XCTAssertEqual(decoded.sampleRate, 16_000, accuracy: 0.1)
        XCTAssertEqual(decoded.duration, 2.0, accuracy: 0.12)
        XCTAssertGreaterThan(decoded.samples.count, 30_000)
        XCTAssertGreaterThan(decoded.rms, 0.05)
    }

    func testAudioFileTranscriberChunkSplittingAndProgressTranscription() async throws {
        // Build 35 s of audio with a quiet gap at 28.0..28.5 s so splitting picks the valley.
        let sr = 16_000
        var samples = [Float](repeating: 0.2, count: sr * 35)
        for i in (sr * 28)..<(sr * 28 + sr / 2) {
            samples[i] = 0.0
        }

        let chunks = AudioFileTranscriber.splitIntoChunks(samples, sampleRate: Double(sr))
        XCTAssertEqual(chunks.count, 2)
        XCTAssertGreaterThanOrEqual(chunks[0].upperBound, sr * 28)
        XCTAssertLessThanOrEqual(chunks[0].upperBound, sr * 28 + sr / 2)
        XCTAssertEqual(chunks[1].lowerBound, chunks[0].upperBound)
        XCTAssertEqual(chunks[1].upperBound, samples.count)

        let wavURL = tempRoot.appendingPathComponent("fixture_transcribe.wav")
        defer { try? FileManager.default.removeItem(at: wavURL) }
        try writeSineFixtureWAV(to: wavURL, sampleRate: 16_000, channels: 1, duration: 1.0, amplitude: 0.2)

        let engine = MockSpeechEngine()
        try await engine.loadModels(asrDirectory: tempRoot, vadModelDirectory: tempRoot)

        let progressLock = OSAllocatedUnfairLock(initialState: [Double]())
        let result = try await AudioFileTranscriber.transcribeFile(
            at: wavURL,
            using: engine,
            onProgress: { value in
                progressLock.withLock { $0.append(value) }
            }
        )

        XCTAssertEqual(result.text, "Hello world.")
        XCTAssertEqual(result.fileName, "fixture_transcribe.wav")
        XCTAssertEqual(result.chunkCount, 1)
        XCTAssertTrue(result.speechDetected)

        let values = progressLock.withLock { $0 }
        XCTAssertEqual(values.first, 0.0)
        XCTAssertEqual(values.last, 1.0)
        for pair in zip(values, values.dropFirst()) {
            XCTAssertLessThanOrEqual(pair.0, pair.1)
        }
    }

    // MARK: - Synthetic Audio Fixtures

    private func writeSineFixtureWAV(
        to url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        duration: TimeInterval,
        amplitude: Float
    ) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ) else {
            throw NSError(domain: "SpeechEngineTests", code: 1)
        }
        let frameCount = AVAudioFrameCount((sampleRate * duration).rounded())
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw NSError(domain: "SpeechEngineTests", code: 2)
        }
        buffer.frameLength = frameCount

        let freq = 440.0
        for ch in 0..<Int(channels) {
            if let data = buffer.floatChannelData?[ch] {
                for i in 0..<Int(frameCount) {
                    data[i] = amplitude * sin(Float(2.0 * Double.pi * freq * Double(i) / sampleRate))
                }
            }
        }

        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)
    }

    private func writeSineFixtureM4A(
        to url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        duration: TimeInterval,
        amplitude: Float
    ) throws {
        guard let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ) else {
            throw NSError(domain: "SpeechEngineTests", code: 3)
        }
        let frameCount = AVAudioFrameCount((sampleRate * duration).rounded())
        guard let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount) else {
            throw NSError(domain: "SpeechEngineTests", code: 4)
        }
        buffer.frameLength = frameCount

        let freq = 440.0
        for ch in 0..<Int(channels) {
            if let data = buffer.floatChannelData?[ch] {
                for i in 0..<Int(frameCount) {
                    data[i] = amplitude * sin(Float(2.0 * Double.pi * freq * Double(i) / sampleRate))
                }
            }
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channels),
            AVEncoderBitRateKey: 64_000
        ]
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)
    }
}

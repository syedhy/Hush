import CryptoKit
import Foundation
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
        XCTAssertEqual(vadHit.sampleRange, 96..<12_192)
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
}

import Accelerate
import AVFoundation
import os
import XCTest
@testable import Hush

@MainActor
final class AudioCaptureTests: XCTestCase {
    func testFinalizeSamplesAcceptsValidSpeechSineWave() throws {
        let sampleRate = 16_000.0
        let sampleCount = 16_000 // 1.0 second
        let frequency = 440.0
        let amplitude: Float = 0.25

        let samples: [Float] = (0..<sampleCount).map { index in
            let phase = 2.0 * Double.pi * frequency * Double(index) / sampleRate
            return amplitude * Float(sin(phase))
        }

        let finalized = try AudioCaptureService.finalizeSamples(samples)

        XCTAssertEqual(finalized.samples.count, sampleCount)
        XCTAssertEqual(finalized.sampleRate, 16_000)
        XCTAssertEqual(finalized.channelCount, 1)
        XCTAssertEqual(finalized.duration, 1.0, accuracy: 0.0001)
        XCTAssertGreaterThan(finalized.rms, AudioCaptureService.minimumRMSThreshold)
    }

    func testFinalizeSamplesRejectsTooShortBuffer() {
        let shortSamples = [Float](repeating: 0.2, count: 2_400) // 0.15 s at 16 kHz

        XCTAssertThrowsError(try AudioCaptureService.finalizeSamples(shortSamples)) { error in
            guard case let AudioCaptureError.tooShort(duration) = error else {
                XCTFail("Expected .tooShort, got \(error)")
                return
            }
            XCTAssertEqual(duration, 0.15, accuracy: 0.0001)
        }
    }

    func testFinalizeSamplesRejectsAllZeroBuffer() {
        let silentSamples = [Float](repeating: 0, count: 8_000) // 0.5 s of zeros

        XCTAssertThrowsError(try AudioCaptureService.finalizeSamples(silentSamples)) { error in
            XCTAssertEqual(error as? AudioCaptureError, .emptyOrSilent)
        }
    }

    func testFinalizeSamplesRejectsSubThresholdRMSBuffer() {
        let quietSamples = [Float](repeating: 0.0005, count: 8_000) // RMS 0.0005 < 0.002

        XCTAssertThrowsError(try AudioCaptureService.finalizeSamples(quietSamples)) { error in
            XCTAssertEqual(error as? AudioCaptureError, .emptyOrSilent)
        }
    }

    func testResampleBufferConverts48kHzStereoTo16kHzMono() throws {
        let inputSampleRate = 48_000.0
        let inputFrameCount: AVAudioFrameCount = 4_800 // 0.1 s at 48 kHz

        guard let sourceFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: inputSampleRate,
            channels: 2,
            interleaved: false
        ) else {
            XCTFail("Failed to create 48 kHz stereo format")
            return
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioCaptureService.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            XCTFail("Failed to create 16 kHz mono format")
            return
        }

        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            XCTFail("Failed to create AVAudioConverter")
            return
        }
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue

        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: inputFrameCount
        ) else {
            XCTFail("Failed to allocate input PCM buffer")
            return
        }
        inputBuffer.frameLength = inputFrameCount

        guard let channelData = inputBuffer.floatChannelData else {
            XCTFail("Missing floatChannelData on input buffer")
            return
        }

        let frequency = 440.0
        let amplitude: Float = 0.3
        for frame in 0..<Int(inputFrameCount) {
            let phase = 2.0 * Double.pi * frequency * Double(frame) / inputSampleRate
            let sample = amplitude * Float(sin(phase))
            channelData[0][frame] = sample
            channelData[1][frame] = sample
        }

        let resampled = try AudioCaptureService.resampleBuffer(
            inputBuffer,
            using: converter,
            targetFormat: targetFormat
        )

        // 0.1 s at 16 kHz = 1,600 samples; Mastering SRC holds ~400 samples of FIR filter priming on a single `.noDataNow` buffer (~1,202 samples).
        XCTAssertTrue((1_100...1_700).contains(resampled.count), "Unexpected resampled count: \(resampled.count)")

        let rms = vDSP.rootMeanSquare(resampled)
        XCTAssertGreaterThan(rms, 0.05)
    }

    func testCancelRecordingResetsStateAndMetersCleanly() {
        let service = AudioCaptureService()
        XCTAssertEqual(service.state, .idle)

        service.cancelRecording()

        XCTAssertEqual(service.state, .idle)
        XCTAssertEqual(service.recordingDuration, 0)
        XCTAssertEqual(service.currentRMS, 0)
        XCTAssertEqual(service.currentPeak, 0)

        service.stopAndCleanUp()
        XCTAssertEqual(service.state, .idle)
    }

    func testMicrophoneAuthorizationStatusMapping() {
        XCTAssertEqual(MicrophoneAuthorizationStatus(avStatus: .notDetermined), .notDetermined)
        XCTAssertEqual(MicrophoneAuthorizationStatus(avStatus: .authorized), .authorized)
        XCTAssertEqual(MicrophoneAuthorizationStatus(avStatus: .denied), .denied)
        XCTAssertEqual(MicrophoneAuthorizationStatus(avStatus: .restricted), .restricted)
        XCTAssertTrue(MicrophoneAuthorizationStatus.authorized.isAuthorized)
        XCTAssertFalse(MicrophoneAuthorizationStatus.denied.isAuthorized)
    }

    func testTapBlockExecutesSafelyOnBackgroundAudioQueue() throws {
        let sourceFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)
        )
        let targetFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        )
        let converter = try XCTUnwrap(AVAudioConverter(from: sourceFormat, to: targetFormat))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0 ..< 4_800 {
            channel[i] = 0.25 * sin(2 * .pi * 440 * Float(i) / 48_000)
        }

        let lock = OSAllocatedUnfairLock(initialState: CaptureBufferState())
        let context = TapResamplingContext(converter: converter, targetFormat: targetFormat)
        let expectation = expectation(description: "Tap callback completes on background queue")

        let tapBlock = AudioCaptureService.makeTapBlock(
            tapContext: context,
            lock: lock
        ) { becameReady, duration, rms, _ in
            XCTAssertTrue(becameReady)
            XCTAssertGreaterThan(duration, 0)
            XCTAssertGreaterThan(rms, 0.05)
            expectation.fulfill()
        }

        DispatchQueue(label: "com.hyder.HushTests.audioTap").async {
            tapBlock(buffer, AVAudioTime(sampleTime: 0, atRate: 48_000))
        }

        wait(for: [expectation], timeout: 2.0)
        let count = lock.withLock { $0.samples.count }
        XCTAssertGreaterThan(count, 0)
    }
}

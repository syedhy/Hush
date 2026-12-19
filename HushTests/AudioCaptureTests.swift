import Accelerate
import AVFoundation
import CoreAudio
import os
import Speech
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
        let quietSamples = [Float](repeating: 0.0001, count: 8_000) // RMS 0.0001 < 0.0005

        XCTAssertThrowsError(try AudioCaptureService.finalizeSamples(quietSamples)) { error in
            XCTAssertEqual(error as? AudioCaptureError, .emptyOrSilent)
        }
    }

    func testFinalizeSamplesAcceptsQuietMicrophoneAboveThreshold() throws {
        XCTAssertEqual(AudioCaptureService.minimumRMSThreshold, 0.0005, accuracy: 1e-6)
        let quietSpeechSamples = [Float](repeating: 0.0008, count: 8_000) // RMS 0.0008 >= 0.0005

        let finalized = try AudioCaptureService.finalizeSamples(quietSpeechSamples)
        XCTAssertEqual(finalized.samples.count, 8_000)
        XCTAssertEqual(finalized.rms, 0.0008, accuracy: 0.0001)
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
        XCTAssertFalse(service.hasReceivedAudioFrames)

        service.cancelRecording()

        XCTAssertEqual(service.state, .idle)
        XCTAssertFalse(service.hasReceivedAudioFrames)
        XCTAssertEqual(service.recordingDuration, 0)
        XCTAssertEqual(service.currentRMS, 0)
        XCTAssertEqual(service.currentPeak, 0)

        service.stopAndCleanUp()
        XCTAssertEqual(service.state, .idle)
        XCTAssertFalse(service.hasReceivedAudioFrames)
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

        struct UncheckedTapPayload: @unchecked Sendable {
            let tapBlock: AVAudioNodeTapBlock
            let buffer: AVAudioPCMBuffer
            let time: AVAudioTime
        }
        let payload = UncheckedTapPayload(
            tapBlock: tapBlock,
            buffer: buffer,
            time: AVAudioTime(sampleTime: 0, atRate: 48_000)
        )

        DispatchQueue(label: "com.hyder.HushTests.audioTap").async {
            payload.tapBlock(payload.buffer, payload.time)
        }

        wait(for: [expectation], timeout: 2.0)
        let count = lock.withLock { $0.samples.count }
        XCTAssertGreaterThan(count, 0)
    }

    func testTapBlockMetersUpdateFromFirstBufferAndPreservePeakAcrossThrottledBuffers() throws {
        let sourceFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)
        )
        let targetFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        )
        let converter = try XCTUnwrap(AVAudioConverter(from: sourceFormat, to: targetFormat))

        func makeBuffer(amplitude: Float) throws -> AVAudioPCMBuffer {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 1_024))
            buffer.frameLength = 1_024
            let channel = try XCTUnwrap(buffer.floatChannelData?[0])
            for i in 0 ..< 1_024 {
                channel[i] = amplitude * sin(2 * .pi * 440 * Float(i) / 48_000)
            }
            return buffer
        }

        let quietBuffer = try makeBuffer(amplitude: 0.05)
        let loudBuffer = try makeBuffer(amplitude: 0.60)
        let mediumBuffer = try makeBuffer(amplitude: 0.15)
        let time = AVAudioTime(sampleTime: 0, atRate: 48_000)

        let emissionsLock = OSAllocatedUnfairLock(initialState: [(becameReady: Bool, rms: Float, peak: Float)]())
        let bufferLock = OSAllocatedUnfairLock(initialState: CaptureBufferState())
        let context = TapResamplingContext(converter: converter, targetFormat: targetFormat)

        let tapBlock = AudioCaptureService.makeTapBlock(
            tapContext: context,
            lock: bufferLock
        ) { becameReady, _, rms, peak in
            emissionsLock.withLock { $0.append((becameReady, rms, peak)) }
        }

        // First buffer emits immediately.
        tapBlock(quietBuffer, time)
        // Second buffer arrives within < 33ms: throttled, but loud peak is accumulated.
        tapBlock(loudBuffer, time)

        var emissions = emissionsLock.withLock { $0 }
        XCTAssertEqual(emissions.count, 1)
        XCTAssertTrue(emissions[0].becameReady)

        // Advance past meterUpdateIntervalSeconds and send medium buffer; accumulated loud peak is emitted.
        Thread.sleep(forTimeInterval: AudioCaptureService.meterUpdateIntervalSeconds + 0.01)
        tapBlock(mediumBuffer, time)

        emissions = emissionsLock.withLock { $0 }
        XCTAssertEqual(emissions.count, 2)
        XCTAssertFalse(emissions[1].becameReady)
        XCTAssertGreaterThan(emissions[1].peak, 0.35)
    }

    func testStopRecordingAsyncWhenIdleThrowsInterruptedWithoutCorruptingState() async {
        let service = AudioCaptureService()
        XCTAssertEqual(service.state, .idle)

        do {
            _ = try await service.stopRecordingAsync()
            XCTFail("Expected stopRecordingAsync() on idle service to throw")
        } catch let error as AudioCaptureError {
            XCTAssertEqual(error, .interrupted("No active recording to stop."))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(service.state, .idle)
    }

    func testTapBlockDynamicallyReplacesConverterWhenBufferFormatChanges() throws {
        let initialFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)
        )
        let targetFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        )
        let initialConverter = try XCTUnwrap(AVAudioConverter(from: initialFormat, to: targetFormat))
        let lock = OSAllocatedUnfairLock(initialState: CaptureBufferState())
        let context = TapResamplingContext(converter: initialConverter, targetFormat: targetFormat)

        let tapBlock = AudioCaptureService.makeTapBlock(
            tapContext: context,
            lock: lock
        ) { _, _, _, _ in }

        // Simulate AirPods SCO switch delivering 16 kHz mono buffer while tap originally had 48 kHz stereo converter.
        let scoFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        )
        let scoBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: scoFormat, frameCapacity: 1_600))
        scoBuffer.frameLength = 1_600
        let scoChannel = try XCTUnwrap(scoBuffer.floatChannelData?[0])
        for i in 0 ..< 1_600 {
            scoChannel[i] = 0.1 * sin(2 * .pi * 440 * Float(i) / 16_000)
        }

        tapBlock(scoBuffer, AVAudioTime(sampleTime: 0, atRate: 16_000))

        XCTAssertEqual(context.converter.inputFormat.sampleRate, 16_000)
        XCTAssertEqual(context.converter.inputFormat.channelCount, 1)
        let accumulatedCount = lock.withLock { $0.samples.count }
        XCTAssertEqual(accumulatedCount, 1_600)
    }

    func testSnapshotSamplesReadsNonDestructivelyWhileRecording() async throws {
        let dummyEngine = SendableDummyEngineObject()
        let lockBox = OSAllocatedUnfairLock<OSAllocatedUnfairLock<CaptureBufferState>?>(initialState: nil)

        let service = AudioCaptureService(
            authorizationStatusProvider: { .authorized },
            engineStarter: { lock, onMeterUpdate in
                lockBox.withLock { $0 = lock }
                lock.withLock { state in
                    state.samples = [Float](repeating: 0.05, count: 6_400)
                    state.hasReceivedFirstValidBuffer = true
                }
                onMeterUpdate(true, 0.4, 0.05, 0.05)
                return (AudioEngineHandle(observedObject: dummyEngine, onStop: {}), "Mock Mic")
            }
        )

        try await service.startRecordingAsync()
        await Task.yield()

        let firstSnapshot = service.snapshotSamples()
        let secondSnapshot = service.snapshotSamples()
        XCTAssertEqual(firstSnapshot.count, 6_400)
        XCTAssertEqual(secondSnapshot.count, 6_400)

        let finalized = try await service.stopRecordingAsync()
        XCTAssertEqual(finalized.samples.count, 6_400)
        XCTAssertTrue(service.snapshotSamples().isEmpty)
    }

    func testConfigurationChangeRestartsEngineAndPreservesBufferedSamples() async throws {
        let firstEngineObject = SendableDummyEngineObject()
        let secondEngineObject = SendableDummyEngineObject()
        let startCount = OSAllocatedUnfairLock(initialState: 0)
        let stopCount = OSAllocatedUnfairLock(initialState: 0)
        let activeLock = OSAllocatedUnfairLock<OSAllocatedUnfairLock<CaptureBufferState>?>(initialState: nil)
        let activeMeter = OSAllocatedUnfairLock<(@Sendable (Bool, TimeInterval, Float, Float) -> Void)?>(initialState: nil)

        let service = AudioCaptureService(
            authorizationStatusProvider: { .authorized },
            engineStarter: { lock, onMeterUpdate in
                activeLock.withLock { $0 = lock }
                activeMeter.withLock { $0 = onMeterUpdate }
                let callNumber = startCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if callNumber == 1 {
                    let handle = AudioEngineHandle(observedObject: firstEngineObject) {
                        stopCount.withLock { $0 += 1 }
                    }
                    return (handle, "AirPods Pro (A2DP)")
                } else {
                    let handle = AudioEngineHandle(observedObject: secondEngineObject) {
                        stopCount.withLock { $0 += 1 }
                    }
                    return (handle, "AirPods Pro (HFP)")
                }
            },
            configChangeRetryDelay: .zero
        )

        try await service.startRecordingAsync()
        await Task.yield()

        // Append initial samples before Bluetooth SCO configuration change.
        activeLock.withLock { $0 }?.withLock { state in
            state.samples.append(contentsOf: [Float](repeating: 0.04, count: 4_000))
            state.hasReceivedFirstValidBuffer = true
        }
        activeMeter.withLock { $0 }?(true, 0.25, 0.04, 0.04)
        await Task.yield()
        XCTAssertEqual(service.state, .recording)
        XCTAssertEqual(service.snapshotSamples().count, 4_000)

        // Simulate AVAudioEngineConfigurationChange firing during recording.
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: firstEngineObject)

        let deadline = ContinuousClock.now + .seconds(2)
        while startCount.withLock({ $0 }) < 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(startCount.withLock { $0 }, 2)
        XCTAssertEqual(stopCount.withLock { $0 }, 1)
        XCTAssertEqual(service.state, .recording)
        XCTAssertEqual(service.inputDeviceName, "AirPods Pro (HFP)")
        XCTAssertEqual(service.snapshotSamples().count, 4_000)

        // Append additional samples on the restarted engine.
        activeLock.withLock { $0 }?.withLock { state in
            state.samples.append(contentsOf: [Float](repeating: 0.04, count: 4_000))
        }

        let finalized = try await service.stopRecordingAsync()
        XCTAssertEqual(finalized.samples.count, 8_000)
        XCTAssertEqual(stopCount.withLock { $0 }, 2)
    }

    func testConfigurationChangeFailsCleanlyWhenDeviceVanishes() async throws {
        let firstEngineObject = SendableDummyEngineObject()
        let startCount = OSAllocatedUnfairLock(initialState: 0)

        let service = AudioCaptureService(
            authorizationStatusProvider: { .authorized },
            engineStarter: { _, _ in
                let callNumber = startCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if callNumber == 1 {
                    return (AudioEngineHandle(observedObject: firstEngineObject, onStop: {}), "AirPods Pro")
                }
                throw AudioCaptureError.microphoneUnavailable
            },
            configChangeRetryDelay: .zero
        )

        try await service.startRecordingAsync()
        await Task.yield()
        XCTAssertEqual(service.state, .arming)

        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: firstEngineObject)

        let deadline = ContinuousClock.now + .seconds(2)
        while service.state == .arming && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(service.state, .failed(.microphoneUnavailable))
        XCTAssertEqual(startCount.withLock { $0 }, 2)
    }

    func testPreferredBuiltInDeviceAndTargetResolutionHelpers() {
        let airPods = AudioInputDevice(
            id: 101,
            uid: "airpods-uid",
            name: "Hyder’s AirPods",
            isBuiltIn: false,
            isDefault: true
        )
        let builtInSecondary = AudioInputDevice(
            id: 102,
            uid: "builtin-secondary",
            name: "Studio Display Mic",
            isBuiltIn: true,
            isDefault: false
        )
        let builtInDefault = AudioInputDevice(
            id: 103,
            uid: "builtin-default",
            name: "MacBook Air Microphone",
            isBuiltIn: true,
            isDefault: true
        )

        XCTAssertNil(AudioCaptureService.preferredBuiltInDevice(from: [airPods]))
        XCTAssertEqual(
            AudioCaptureService.preferredBuiltInDevice(from: [airPods, builtInSecondary]),
            builtInSecondary
        )
        XCTAssertEqual(
            AudioCaptureService.preferredBuiltInDevice(from: [builtInSecondary, builtInDefault]),
            builtInDefault
        )

        // Automatic mode selects default device.
        XCTAssertEqual(
            AudioCaptureService.resolveTargetInputDevice(from: [builtInSecondary, airPods], selectedUID: nil),
            airPods
        )
        // Explicit UID selects matching device even when not default.
        XCTAssertEqual(
            AudioCaptureService.resolveTargetInputDevice(from: [builtInSecondary, airPods], selectedUID: "builtin-secondary"),
            builtInSecondary
        )
        // Disconnected explicit UID falls back to default device.
        XCTAssertEqual(
            AudioCaptureService.resolveTargetInputDevice(from: [builtInSecondary, airPods], selectedUID: "missing-uid"),
            airPods
        )
        // Forced built-in preference picks built-in even when default is external.
        XCTAssertEqual(
            AudioCaptureService.resolveTargetInputDevice(
                from: [airPods, builtInSecondary],
                selectedUID: nil,
                preferBuiltIn: true
            ),
            builtInSecondary
        )
    }

    func testShouldTriggerZeroStreamFallbackConditions() {
        let airPods = AudioInputDevice(
            id: 101,
            uid: "airpods-uid",
            name: "AirPods Pro",
            isBuiltIn: false,
            isDefault: true
        )
        let builtIn = AudioInputDevice(
            id: 102,
            uid: "builtin-uid",
            name: "MacBook Air Microphone",
            isBuiltIn: true,
            isDefault: false
        )

        // Triggers when Automatic, external active device, pure zeros >= 0.65s, and built-in exists.
        XCTAssertTrue(
            AudioCaptureService.shouldTriggerZeroStreamFallback(
                isAutomaticMode: true,
                activeDevice: airPods,
                hasFailedOverToBuiltIn: false,
                hasReceivedNonZeroAudio: false,
                zeroStreamSeconds: 0.65,
                availableDevices: [airPods, builtIn]
            )
        )

        // Does not trigger below threshold.
        XCTAssertFalse(
            AudioCaptureService.shouldTriggerZeroStreamFallback(
                isAutomaticMode: true,
                activeDevice: airPods,
                hasFailedOverToBuiltIn: false,
                hasReceivedNonZeroAudio: false,
                zeroStreamSeconds: 0.64,
                availableDevices: [airPods, builtIn]
            )
        )

        // Does not trigger when user explicitly chose a device.
        XCTAssertFalse(
            AudioCaptureService.shouldTriggerZeroStreamFallback(
                isAutomaticMode: false,
                activeDevice: airPods,
                hasFailedOverToBuiltIn: false,
                hasReceivedNonZeroAudio: false,
                zeroStreamSeconds: 1.0,
                availableDevices: [airPods, builtIn]
            )
        )

        // Does not trigger if active device is already built-in.
        XCTAssertFalse(
            AudioCaptureService.shouldTriggerZeroStreamFallback(
                isAutomaticMode: true,
                activeDevice: builtIn,
                hasFailedOverToBuiltIn: false,
                hasReceivedNonZeroAudio: false,
                zeroStreamSeconds: 1.0,
                availableDevices: [airPods, builtIn]
            )
        )

        // Does not trigger if speech/non-zero audio was already received before a pause.
        XCTAssertFalse(
            AudioCaptureService.shouldTriggerZeroStreamFallback(
                isAutomaticMode: true,
                activeDevice: airPods,
                hasFailedOverToBuiltIn: false,
                hasReceivedNonZeroAudio: true,
                zeroStreamSeconds: 1.0,
                availableDevices: [airPods, builtIn]
            )
        )

        // Does not trigger twice or when no built-in microphone exists.
        XCTAssertFalse(
            AudioCaptureService.shouldTriggerZeroStreamFallback(
                isAutomaticMode: true,
                activeDevice: airPods,
                hasFailedOverToBuiltIn: true,
                hasReceivedNonZeroAudio: false,
                zeroStreamSeconds: 1.0,
                availableDevices: [airPods, builtIn]
            )
        )
        XCTAssertFalse(
            AudioCaptureService.shouldTriggerZeroStreamFallback(
                isAutomaticMode: true,
                activeDevice: airPods,
                hasFailedOverToBuiltIn: false,
                hasReceivedNonZeroAudio: false,
                zeroStreamSeconds: 1.0,
                availableDevices: [airPods]
            )
        )
    }

    func testZeroStreamAutoFallbackSwitchesToBuiltInMidCaptureAndClearsZeroLeadIn() async throws {
        let airPods = AudioInputDevice(
            id: 201,
            uid: "airpods-uid",
            name: "AirPods Pro",
            isBuiltIn: false,
            isDefault: true
        )
        let builtIn = AudioInputDevice(
            id: 202,
            uid: "builtin-uid",
            name: "MacBook Air Microphone",
            isBuiltIn: true,
            isDefault: false
        )

        let sourceFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        )
        let targetFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        )

        let startedDeviceIDs = OSAllocatedUnfairLock(initialState: [AudioDeviceID?]())
        let stopCount = OSAllocatedUnfairLock(initialState: 0)
        let activeLock = OSAllocatedUnfairLock<OSAllocatedUnfairLock<CaptureBufferState>?>(initialState: nil)
        let activeMeter = OSAllocatedUnfairLock<(@Sendable (Bool, TimeInterval, Float, Float) -> Void)?>(initialState: nil)

        let service = AudioCaptureService(
            authorizationStatusProvider: { .authorized },
            deviceEngineStarter: { targetDevice, explicitDeviceID, lock, onMeterUpdate in
                activeLock.withLock { $0 = lock }
                activeMeter.withLock { $0 = onMeterUpdate }
                startedDeviceIDs.withLock { $0.append(explicitDeviceID) }
                let handle = AudioEngineHandle(observedObject: SendableDummyEngineObject()) {
                    stopCount.withLock { $0 += 1 }
                }
                return (handle, targetDevice?.name ?? "Unknown")
            },
            inputDevicesProvider: { [airPods, builtIn] }
        )

        try await service.startRecordingAsync()
        XCTAssertEqual(service.inputDeviceName, "AirPods Pro")
        XCTAssertEqual(startedDeviceIDs.withLock { $0 }, [nil])

        let converter = try XCTUnwrap(AVAudioConverter(from: sourceFormat, to: targetFormat))
        let tapContext = TapResamplingContext(converter: converter, targetFormat: targetFormat)
        let lock = try XCTUnwrap(activeLock.withLock { $0 })
        let meter = try XCTUnwrap(activeMeter.withLock { $0 })
        let zeroTap = AudioCaptureService.makeTapBlock(tapContext: tapContext, lock: lock, onMeterUpdate: meter)

        // Feed 0.70 s of digital zeros (11,200 samples at 16 kHz).
        let zeroBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 11_200))
        zeroBuffer.frameLength = 11_200
        if let channel = zeroBuffer.floatChannelData?[0] {
            for i in 0..<11_200 {
                channel[i] = 0
            }
        }
        zeroTap(zeroBuffer, AVAudioTime(sampleTime: 0, atRate: 16_000))

        let deadline = ContinuousClock.now + .seconds(2)
        while service.inputDeviceName != "MacBook Air Microphone" && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(service.inputDeviceName, "MacBook Air Microphone")
        XCTAssertEqual(startedDeviceIDs.withLock { $0 }, [nil, builtIn.id])
        XCTAssertEqual(stopCount.withLock { $0 }, 1)
        XCTAssertEqual(service.state, .recording)
        XCTAssertTrue(service.snapshotSamples().isEmpty, "Pure-zero lead-in should be cleared on failover")

        // Feed 0.5 s of real speech audio on the built-in mic tap.
        let speechConverter = try XCTUnwrap(AVAudioConverter(from: sourceFormat, to: targetFormat))
        let speechContext = TapResamplingContext(converter: speechConverter, targetFormat: targetFormat)
        let speechLock = try XCTUnwrap(activeLock.withLock { $0 })
        let speechMeter = try XCTUnwrap(activeMeter.withLock { $0 })
        let speechTap = AudioCaptureService.makeTapBlock(
            tapContext: speechContext,
            lock: speechLock,
            onMeterUpdate: speechMeter
        )
        let speechBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 8_000))
        speechBuffer.frameLength = 8_000
        if let channel = speechBuffer.floatChannelData?[0] {
            for i in 0..<8_000 {
                channel[i] = 0.2 * sin(2 * .pi * 440 * Float(i) / 16_000)
            }
        }
        speechTap(speechBuffer, AVAudioTime(sampleTime: 0, atRate: 16_000))

        let finalized = try await service.stopRecordingAsync()
        XCTAssertEqual(finalized.samples.count, 8_000)
        XCTAssertGreaterThan(finalized.rms, 0.05)
    }

    func testZeroStreamDoesNotFallbackWhenInputDeviceExplicitlySelected() async throws {
        let blackHole = AudioInputDevice(
            id: 301,
            uid: "blackhole-2ch",
            name: "BlackHole 2ch",
            isBuiltIn: false,
            isDefault: false
        )
        let builtIn = AudioInputDevice(
            id: 302,
            uid: "builtin-uid",
            name: "MacBook Air Microphone",
            isBuiltIn: true,
            isDefault: true
        )

        let sourceFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        )
        let targetFormat = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        )

        let startCount = OSAllocatedUnfairLock(initialState: 0)
        let activeLock = OSAllocatedUnfairLock<OSAllocatedUnfairLock<CaptureBufferState>?>(initialState: nil)
        let activeMeter = OSAllocatedUnfairLock<(@Sendable (Bool, TimeInterval, Float, Float) -> Void)?>(initialState: nil)

        let service = AudioCaptureService(
            authorizationStatusProvider: { .authorized },
            deviceEngineStarter: { targetDevice, _, lock, onMeterUpdate in
                startCount.withLock { $0 += 1 }
                activeLock.withLock { $0 = lock }
                activeMeter.withLock { $0 = onMeterUpdate }
                return (AudioEngineHandle(observedObject: SendableDummyEngineObject(), onStop: {}), targetDevice?.name ?? "")
            },
            inputDevicesProvider: { [builtIn, blackHole] }
        )

        service.selectedInputDeviceUID = blackHole.uid
        try await service.startRecordingAsync()
        XCTAssertEqual(service.inputDeviceName, "BlackHole 2ch")

        let converter = try XCTUnwrap(AVAudioConverter(from: sourceFormat, to: targetFormat))
        let tapContext = TapResamplingContext(converter: converter, targetFormat: targetFormat)
        let lock = try XCTUnwrap(activeLock.withLock { $0 })
        let meter = try XCTUnwrap(activeMeter.withLock { $0 })
        let zeroTap = AudioCaptureService.makeTapBlock(tapContext: tapContext, lock: lock, onMeterUpdate: meter)

        let zeroBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 12_800))
        zeroBuffer.frameLength = 12_800
        if let channel = zeroBuffer.floatChannelData?[0] {
            for i in 0..<12_800 {
                channel[i] = 0
            }
        }
        zeroTap(zeroBuffer, AVAudioTime(sampleTime: 0, atRate: 16_000))

        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(startCount.withLock { $0 }, 1)
        XCTAssertEqual(service.inputDeviceName, "BlackHole 2ch")

        service.cancelRecording()
    }

    func testSoundFeedbackServiceSynthesizesValidWAVChimesAndPlaysSafely() {
        var playedPayloads: [Data] = []
        let customPlayerService = SoundFeedbackService { data in
            playedPayloads.append(data)
        }

        let chimes = [
            customPlayerService.listeningStartedWAVData,
            customPlayerService.finishedWAVData,
            customPlayerService.copiedWAVData
        ]

        for wavData in chimes {
            XCTAssertGreaterThan(wavData.count, 44)
            XCTAssertEqual(String(decoding: wavData[0..<4], as: UTF8.self), "RIFF")
            XCTAssertEqual(String(decoding: wavData[8..<12], as: UTF8.self), "WAVE")
            XCTAssertEqual(String(decoding: wavData[12..<16], as: UTF8.self), "fmt ")
            XCTAssertEqual(String(decoding: wavData[36..<40], as: UTF8.self), "data")

            let sampleRate = wavData.withUnsafeBytes { bytes in
                bytes.loadUnaligned(fromByteOffset: 24, as: UInt32.self).littleEndian
            }
            let channels = wavData.withUnsafeBytes { bytes in
                bytes.loadUnaligned(fromByteOffset: 22, as: UInt16.self).littleEndian
            }
            let bitsPerSample = wavData.withUnsafeBytes { bytes in
                bytes.loadUnaligned(fromByteOffset: 34, as: UInt16.self).littleEndian
            }
            let dataBytes = wavData.withUnsafeBytes { bytes in
                bytes.loadUnaligned(fromByteOffset: 40, as: UInt32.self).littleEndian
            }

            XCTAssertEqual(sampleRate, 44_100)
            XCTAssertEqual(channels, 1)
            XCTAssertEqual(bitsPerSample, 16)
            XCTAssertEqual(Int(dataBytes) + 44, wavData.count)

            let durationSeconds = Double(dataBytes / 2) / Double(sampleRate)
            XCTAssertGreaterThanOrEqual(durationSeconds, 0.085)
            XCTAssertLessThanOrEqual(durationSeconds, 0.145)

            // Verify gentle amplitude envelope (non-zero, well below clipping).
            let sampleCount = Int(dataBytes) / 2
            var maxAbs: Int32 = 0
            wavData.withUnsafeBytes { bytes in
                for index in 0..<sampleCount {
                    let sample = Int32(abs(Int32(bytes.loadUnaligned(fromByteOffset: 44 + index * 2, as: Int16.self).littleEndian)))
                    maxAbs = max(maxAbs, sample)
                }
            }
            let peakNormalized = Double(maxAbs) / Double(Int16.max)
            XCTAssertGreaterThan(peakNormalized, 0.05)
            XCTAssertLessThanOrEqual(peakNormalized, 0.22)
            XCTAssertNotNil(NSSound(data: wavData))
        }

        customPlayerService.playListeningStarted()
        customPlayerService.playFinished()
        customPlayerService.playCopied()
        XCTAssertEqual(playedPayloads.count, 3)

        // Also exercise the real NSSound playback path safely without throwing or blocking.
        let realService = SoundFeedbackService()
        realService.playListeningStarted()
        realService.playFinished()
        realService.playCopied()
    }

    func testWakeWordMatchesDefaultAndCustomPhrasesAndRejectsFalsePositives() {
        // Default "Hey Hush" phrase and tight ASR variants.
        XCTAssertTrue(WakeWordService.matchesWakePhrase(transcript: "Hey Hush", wakePhrase: "Hey Hush"))
        XCTAssertTrue(WakeWordService.matchesWakePhrase(transcript: "hey, hush!", wakePhrase: "Hey Hush"))
        XCTAssertTrue(WakeWordService.matchesWakePhrase(transcript: "Um... HEY HUSH please start", wakePhrase: "Hey Hush"))
        XCTAssertTrue(WakeWordService.matchesWakePhrase(transcript: "Hay hush.", wakePhrase: "Hey Hush"))
        XCTAssertTrue(WakeWordService.matchesWakePhrase(transcript: "Hi hush!", wakePhrase: "Hey Hush"))
        XCTAssertTrue(WakeWordService.matchesWakePhrase(transcript: "hey hus", wakePhrase: "Hey Hush"))

        // Custom wake phrase matching (case/punctuation-insensitive word boundary).
        XCTAssertTrue(WakeWordService.matchesWakePhrase(transcript: "Hey, Nova!", wakePhrase: "Hey Nova"))
        XCTAssertTrue(WakeWordService.matchesWakePhrase(transcript: "ok HEY NOVA open notes", wakePhrase: "Hey Nova"))

        // False-positive rejections.
        XCTAssertFalse(WakeWordService.matchesWakePhrase(transcript: "I'm rushing", wakePhrase: "Hey Hush"))
        XCTAssertFalse(WakeWordService.matchesWakePhrase(transcript: "say hushpuppy", wakePhrase: "Hey Hush"))
        XCTAssertFalse(WakeWordService.matchesWakePhrase(transcript: "hey harsh", wakePhrase: "Hey Hush"))
        XCTAssertFalse(WakeWordService.matchesWakePhrase(transcript: "a hush fell over the room", wakePhrase: "Hey Hush"))
        XCTAssertFalse(WakeWordService.matchesWakePhrase(transcript: "hey", wakePhrase: "Hey Hush"))
        XCTAssertFalse(WakeWordService.matchesWakePhrase(transcript: "hush", wakePhrase: "Hey Hush"))
        XCTAssertFalse(WakeWordService.matchesWakePhrase(transcript: "hey novation", wakePhrase: "Hey Nova"))
        XCTAssertFalse(WakeWordService.matchesWakePhrase(transcript: "hey hush", wakePhrase: "Hey Nova"))
        XCTAssertFalse(WakeWordService.matchesWakePhrase(transcript: "hey hush", wakePhrase: "   "))
    }

    func testWakeWordServiceDefaultsDisabledAndPersistsInUserDefaults() throws {
        let defaultService = WakeWordService()
        XCTAssertFalse(defaultService.isEnabled)
        XCTAssertEqual(defaultService.wakePhrase, "Hey Hush")
        XCTAssertEqual(defaultService.state, .disabled)
        XCTAssertFalse(defaultService.isListening)

        let suiteName = "com.hyder.HushTests.wakeWord.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let writer = WakeWordService(userDefaults: defaults)
        XCTAssertFalse(writer.isEnabled)
        XCTAssertEqual(writer.wakePhrase, "Hey Hush")

        writer.isEnabled = true
        writer.wakePhrase = "  Hey Nova  "
        XCTAssertEqual(writer.wakePhrase, "Hey Nova")

        let reader = WakeWordService(userDefaults: defaults)
        XCTAssertTrue(reader.isEnabled)
        XCTAssertEqual(reader.wakePhrase, "Hey Nova")
        XCTAssertEqual(reader.state, .stopped)

        reader.wakePhrase = "   "
        XCTAssertEqual(reader.wakePhrase, "Hey Hush")
        XCTAssertEqual(defaults.string(forKey: WakeWordService.wakePhraseDefaultsKey), "Hey Hush")
    }

    func testWakeWordRefusesStartWhenOnDeviceRecognitionUnavailable() async {
        let startCount = OSAllocatedUnfairLock(initialState: 0)
        let service = WakeWordService(
            speechAuthorizationStatusProvider: { SFSpeechRecognizerAuthorizationStatus.authorized },
            microphoneAuthorizationStatusProvider: { AVAuthorizationStatus.authorized },
            onDeviceAvailabilityChecker: { false },
            pipelineStarter: { _, _, _, _, _ in
                startCount.withLock { $0 += 1 }
                return WakeWordPipelineHandle(observedObject: nil, onStop: {})
            }
        )

        let started = await service.requestAuthorizationAndStart()
        XCTAssertFalse(started)
        XCTAssertFalse(service.isEnabled)
        XCTAssertFalse(service.isListening)
        XCTAssertEqual(startCount.withLock { $0 }, 0)
        XCTAssertNotNil(service.statusError)
    }

    func testWakeWordBluetoothProtectionPauseResumeAndCooldown() {
        let nowBox = OSAllocatedUnfairLock<TimeInterval>(initialState: 100.0)
        let startedDeviceIDs = OSAllocatedUnfairLock<[AudioDeviceID?]>(initialState: [])
        let stopCount = OSAllocatedUnfairLock(initialState: 0)
        let burstCancelCount = OSAllocatedUnfairLock(initialState: 0)
        var triggerCount = 0

        let service = WakeWordService(
            speechAuthorizationStatusProvider: { SFSpeechRecognizerAuthorizationStatus.authorized },
            microphoneAuthorizationStatusProvider: { AVAuthorizationStatus.authorized },
            onDeviceAvailabilityChecker: { true },
            isBluetoothConnectedProvider: { true },
            builtInMicIDProvider: { 42 },
            pipelineStarter: { deviceID, _, _, _, _ in
                startedDeviceIDs.withLock { $0.append(deviceID) }
                return WakeWordPipelineHandle(
                    observedObject: nil,
                    onCancelActiveBurst: { burstCancelCount.withLock { $0 += 1 } },
                    onStop: { stopCount.withLock { $0 += 1 } }
                )
            },
            clock: { nowBox.withLock { $0 } },
            cooldownSeconds: 1.8
        )
        service.onWakePhraseDetected = { triggerCount += 1 }
        service.isEnabled = true
        service.start()

        // Bluetooth connected -> pinned to built-in mic ID 42.
        XCTAssertTrue(service.isListening)
        XCTAssertTrue(service.usingBuiltInMicForBluetoothProtection)
        XCTAssertEqual(startedDeviceIDs.withLock { $0 }, [42])

        // First trigger succeeds and cancels active burst.
        XCTAssertTrue(service.processRecognizedTranscript("Hey Hush"))
        XCTAssertEqual(triggerCount, 1)
        XCTAssertEqual(burstCancelCount.withLock { $0 }, 1)

        // Second match inside 1.8s cooldown is ignored.
        nowBox.withLock { $0 = 101.0 }
        XCTAssertFalse(service.processRecognizedTranscript("Hey Hush"))
        XCTAssertEqual(triggerCount, 1)

        // After cooldown expires, next match triggers.
        nowBox.withLock { $0 = 102.0 }
        XCTAssertTrue(service.processRecognizedTranscript("Hey, Hush!"))
        XCTAssertEqual(triggerCount, 2)

        // Pause releases pipeline and ignores transcripts.
        service.pauseForDictation()
        XCTAssertTrue(service.isPausedForDictation)
        XCTAssertEqual(service.state, .pausedForDictation)
        XCTAssertEqual(stopCount.withLock { $0 }, 1)
        nowBox.withLock { $0 = 110.0 }
        XCTAssertFalse(service.processRecognizedTranscript("Hey Hush"))
        XCTAssertEqual(triggerCount, 2)

        // Resume restarts pipeline with Bluetooth protection disabled if user opts out.
        service.preferBuiltInMicWhenBluetoothConnected = false
        service.resumeAfterDictation()
        XCTAssertFalse(service.isPausedForDictation)
        XCTAssertTrue(service.isListening)
        XCTAssertFalse(service.usingBuiltInMicForBluetoothProtection)
        XCTAssertEqual(startedDeviceIDs.withLock { $0 }, [42, nil])

        service.stop()
        XCTAssertEqual(stopCount.withLock { $0 }, 2)
        XCTAssertFalse(service.isListening)
    }
}

private final class SendableDummyEngineObject: NSObject, @unchecked Sendable {}

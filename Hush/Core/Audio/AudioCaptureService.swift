import Accelerate
import AVFoundation
import CoreAudio
import Foundation
import Observation
import os

/// Lifecycle states for on-demand microphone audio capture.
enum AudioCaptureState: Equatable, Sendable {
    case idle
    case arming
    case recording
    case finalizing
    case cancelled
    case failed(AudioCaptureError)
}

/// Typed errors surfaced during audio capture, conversion, or validation.
enum AudioCaptureError: LocalizedError, Equatable, Sendable {
    case permissionDenied
    case microphoneUnavailable
    case formatMismatch(String)
    case conversionFailed(String)
    case interrupted(String)
    case tooShort(duration: TimeInterval)
    case emptyOrSilent
    case alreadyRecording

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Microphone access is not authorized."
        case .microphoneUnavailable:
            return "No audio input device is available."
        case .formatMismatch(let detail):
            return "Audio input format mismatch: \(detail)"
        case .conversionFailed(let detail):
            return "Audio resampling failed: \(detail)"
        case .interrupted(let reason):
            return "Audio capture interrupted: \(reason)"
        case .tooShort(let duration):
            return String(format: "Recording too short (%.2fs).", duration)
        case .emptyOrSilent:
            return "No audio signal detected (silent input)."
        case .alreadyRecording:
            return "Audio capture is already active."
        }
    }
}

/// Validated 16 kHz mono Float32 PCM output ready for VAD/ASR inference.
struct FinalizedAudio: Equatable, Sendable {
    let samples: [Float]
    let sampleRate: Double
    let channelCount: Int
    let duration: TimeInterval
    let rms: Float
}

/// Thread-safe sample accumulation state shared with the real-time audio tap.
struct CaptureBufferState: Sendable {
    var samples: [Float] = []
    var hasReceivedFirstValidBuffer: Bool = false
    var lastMeterUpdateTime: CFAbsoluteTime = 0
}

/// Isolates non-Sendable `AVAudioConverter` / `AVAudioFormat` instances per active tap.
/// `AVAudioEngine` invokes the tap callback serially on its internal render queue.
final class TapResamplingContext: @unchecked Sendable {
    let converter: AVAudioConverter
    let targetFormat: AVAudioFormat

    init(converter: AVAudioConverter, targetFormat: AVAudioFormat) {
        self.converter = converter
        self.targetFormat = targetFormat
    }
}

/// On-demand `AVAudioEngine` capture service producing 16 kHz mono `Float32` PCM in memory.
@MainActor
@Observable
final class AudioCaptureService: AppResource {
    nonisolated static let targetSampleRate: Double = 16_000
    nonisolated static let targetChannelCount: AVAudioChannelCount = 1
    nonisolated static let minimumDurationSeconds: TimeInterval = 0.3
    nonisolated static let minimumSampleCount: Int = 4_800
    nonisolated static let minimumRMSThreshold: Float = 0.002
    nonisolated static let maxRecordingSamples: Int = 16_000 * 60 * 30 // 30 minutes
    nonisolated private static let meterUpdateIntervalSeconds: CFAbsoluteTime = 1.0 / 30.0
    nonisolated private static let initialSampleCapacity: Int = 16_000 * 10 // 10 seconds preallocation
    nonisolated private static let tapBufferSize: AVAudioFrameCount = 1_024

    private(set) var state: AudioCaptureState = .idle
    private(set) var recordingDuration: TimeInterval = 0
    private(set) var currentRMS: Float = 0
    private(set) var currentPeak: Float = 0
    private(set) var inputDeviceName: String = ""

    @ObservationIgnored
    private var engine: AVAudioEngine?

    @ObservationIgnored
    private var configChangeTask: Task<Void, Never>?

    @ObservationIgnored
    private let bufferLock = OSAllocatedUnfairLock(initialState: CaptureBufferState())

    @ObservationIgnored
    private var captureSessionID: UInt64 = 0

    deinit {
        configChangeTask?.cancel()
    }

    /// Creates and starts an `AVAudioEngine` session on demand, transitioning to `.arming`.
    func startRecording() throws {
        switch state {
        case .arming, .recording, .finalizing:
            throw AudioCaptureError.alreadyRecording
        case .idle, .cancelled, .failed:
            break
        }

        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            state = .failed(.permissionDenied)
            throw AudioCaptureError.permissionDenied
        }

        guard let deviceName = Self.defaultInputDeviceName() else {
            inputDeviceName = ""
            state = .failed(.microphoneUnavailable)
            throw AudioCaptureError.microphoneUnavailable
        }
        inputDeviceName = deviceName

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode
        let hardwareFormat = inputNode.outputFormat(forBus: 0)

        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            let error = AudioCaptureError.formatMismatch(
                "Invalid hardware format (\(hardwareFormat.sampleRate) Hz, \(hardwareFormat.channelCount) ch)."
            )
            state = .failed(error)
            throw error
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: Self.targetChannelCount,
            interleaved: false
        ) else {
            let error = AudioCaptureError.formatMismatch("Unable to construct 16 kHz mono Float32 format.")
            state = .failed(error)
            throw error
        }

        guard let converter = AVAudioConverter(from: hardwareFormat, to: targetFormat) else {
            let error = AudioCaptureError.formatMismatch(
                "Unable to create converter from \(hardwareFormat.sampleRate) Hz / \(hardwareFormat.channelCount) ch."
            )
            state = .failed(error)
            throw error
        }

        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue

        captureSessionID &+= 1
        let activeSessionID = captureSessionID

        bufferLock.withLock { bufferState in
            bufferState.samples.removeAll(keepingCapacity: true)
            bufferState.samples.reserveCapacity(Self.initialSampleCapacity)
            bufferState.hasReceivedFirstValidBuffer = false
            bufferState.lastMeterUpdateTime = 0
        }

        recordingDuration = 0
        currentRMS = 0
        currentPeak = 0
        state = .arming

        let tapContext = TapResamplingContext(converter: converter, targetFormat: targetFormat)
        let lock = bufferLock

        Self.installResamplingTap(
            on: inputNode,
            bufferSize: Self.tapBufferSize,
            format: hardwareFormat,
            tapContext: tapContext,
            lock: lock
        ) { [weak self] becameReady, duration, rms, peak in
            Task { @MainActor [weak self] in
                guard let self, self.captureSessionID == activeSessionID else { return }
                if becameReady && self.state == .arming {
                    self.state = .recording
                }
                guard self.state == .arming || self.state == .recording else { return }
                self.recordingDuration = duration
                self.currentRMS = rms
                self.currentPeak = peak
            }
        }

        observeConfigurationChanges(for: newEngine, sessionID: activeSessionID)
        newEngine.prepare()

        do {
            try newEngine.start()
            engine = newEngine
        } catch {
            inputNode.removeTap(onBus: 0)
            newEngine.stop()
            configChangeTask?.cancel()
            configChangeTask = nil
            clearBufferedSamples()

            let captureError = AudioCaptureError.interrupted(error.localizedDescription)
            state = .failed(captureError)
            throw captureError
        }
    }

    /// Stops capture immediately, tears down `AVAudioEngine`, and validates the buffered PCM.
    func stopRecording() throws -> FinalizedAudio {
        switch state {
        case .arming, .recording:
            break
        case .failed(let existingError):
            throw existingError
        default:
            throw AudioCaptureError.interrupted("No active recording to stop.")
        }

        state = .finalizing
        captureSessionID &+= 1
        stopEngineAndRemoveTap()

        let samples = drainBufferedSamples()
        resetMeters()

        do {
            let finalized = try Self.finalizeSamples(samples)
            state = .idle
            return finalized
        } catch let error as AudioCaptureError {
            state = .failed(error)
            throw error
        }
    }

    /// Cancels any active capture, clears in-memory samples, and returns cleanly to `.idle`.
    func cancelRecording() {
        captureSessionID &+= 1
        stopEngineAndRemoveTap()
        clearBufferedSamples()
        resetMeters()
        state = .cancelled
        state = .idle
    }

    /// `AppResource` teardown hook invoked on app termination.
    func stopAndCleanUp() {
        cancelRecording()
    }

    // MARK: - Pure Static Helpers (Testable Without Hardware)

    /// Installs an `AVAudioNode` tap in a strictly `nonisolated` context so Swift 6 never
    /// inserts `@MainActor` queue assertions onto CoreAudio's real-time callback thread.
    nonisolated static func installResamplingTap(
        on inputNode: AVAudioInputNode,
        bufferSize: AVAudioFrameCount,
        format: AVAudioFormat,
        tapContext: TapResamplingContext,
        lock: OSAllocatedUnfairLock<CaptureBufferState>,
        onMeterUpdate: @escaping @Sendable (_ becameReady: Bool, _ duration: TimeInterval, _ rms: Float, _ peak: Float) -> Void
    ) {
        let block = makeTapBlock(
            tapContext: tapContext,
            lock: lock,
            onMeterUpdate: onMeterUpdate
        )
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: format, block: block)
    }

    nonisolated static func makeTapBlock(
        tapContext: TapResamplingContext,
        lock: OSAllocatedUnfairLock<CaptureBufferState>,
        onMeterUpdate: @escaping @Sendable (_ becameReady: Bool, _ duration: TimeInterval, _ rms: Float, _ peak: Float) -> Void
    ) -> AVAudioNodeTapBlock {
        { inputBuffer, _ in
            guard inputBuffer.frameLength > 0 else { return }

            guard let resampled = try? resampleBuffer(
                inputBuffer,
                using: tapContext.converter,
                targetFormat: tapContext.targetFormat
            ), !resampled.isEmpty else {
                return
            }

            let rms = vDSP.rootMeanSquare(resampled)
            let peak = vDSP.maximumMagnitude(resampled)
            let now = CFAbsoluteTimeGetCurrent()

            let snapshot: (becameReady: Bool, shouldEmitMeters: Bool, duration: TimeInterval) = lock.withLock { data in
                let remainingCapacity = maxRecordingSamples - data.samples.count
                if remainingCapacity > 0 {
                    if resampled.count <= remainingCapacity {
                        data.samples.append(contentsOf: resampled)
                    } else {
                        data.samples.append(contentsOf: resampled.prefix(remainingCapacity))
                    }
                }

                var becameReady = false
                if !data.hasReceivedFirstValidBuffer {
                    data.hasReceivedFirstValidBuffer = true
                    becameReady = true
                }

                let shouldEmit = becameReady || (now - data.lastMeterUpdateTime >= meterUpdateIntervalSeconds)
                if shouldEmit {
                    data.lastMeterUpdateTime = now
                }

                let duration = Double(data.samples.count) / targetSampleRate
                return (becameReady, shouldEmit, duration)
            }

            guard snapshot.shouldEmitMeters else { return }
            onMeterUpdate(snapshot.becameReady, snapshot.duration, rms, peak)
        }
    }

    /// Resamples a hardware `AVAudioPCMBuffer` into 16 kHz mono non-interleaved `Float32` samples.
    nonisolated static func resampleBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        targetFormat: AVAudioFormat
    ) throws -> [Float] {
        guard inputBuffer.frameLength > 0 else {
            return []
        }

        let ratio = targetFormat.sampleRate / inputBuffer.format.sampleRate
        let outputCapacity = AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 16

        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: outputCapacity
        ) else {
            throw AudioCaptureError.conversionFailed("Failed to allocate output PCM buffer.")
        }

        var didProvideInput = false
        var conversionError: NSError?

        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if didProvideInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        if status == .error {
            throw AudioCaptureError.conversionFailed(
                conversionError?.localizedDescription ?? "AVAudioConverter returned an error."
            )
        }

        let frameCount = Int(outputBuffer.frameLength)
        guard frameCount > 0, let channelData = outputBuffer.floatChannelData?[0] else {
            return []
        }

        return Array(UnsafeBufferPointer(start: channelData, count: frameCount))
    }

    /// Validates duration (`>= 0.3 s` / `4,800` samples) and signal level (`RMS >= 0.002`).
    nonisolated static func finalizeSamples(_ samples: [Float]) throws -> FinalizedAudio {
        let duration = Double(samples.count) / targetSampleRate

        guard samples.count >= minimumSampleCount else {
            throw AudioCaptureError.tooShort(duration: duration)
        }

        let rms = vDSP.rootMeanSquare(samples)
        let hasNonZeroSample = samples.contains { abs($0) > 1e-6 }

        guard rms >= minimumRMSThreshold, hasNonZeroSample else {
            throw AudioCaptureError.emptyOrSilent
        }

        return FinalizedAudio(
            samples: samples,
            sampleRate: targetSampleRate,
            channelCount: Int(targetChannelCount),
            duration: duration,
            rms: rms
        )
    }

    // MARK: - Private Helpers

    private func stopEngineAndRemoveTap() {
        configChangeTask?.cancel()
        configChangeTask = nil

        guard let activeEngine = engine else { return }
        activeEngine.inputNode.removeTap(onBus: 0)
        activeEngine.stop()
        engine = nil
    }

    private func observeConfigurationChanges(for targetEngine: AVAudioEngine, sessionID: UInt64) {
        configChangeTask?.cancel()
        configChangeTask = Task { [weak self] in
            let notifications = NotificationCenter.default.notifications(
                named: .AVAudioEngineConfigurationChange,
                object: targetEngine
            )
            for await _ in notifications {
                guard !Task.isCancelled else { break }
                self?.handleConfigurationChange(forSession: sessionID)
            }
        }
    }

    private func handleConfigurationChange(forSession sessionID: UInt64) {
        guard captureSessionID == sessionID else { return }
        guard state == .arming || state == .recording else { return }

        captureSessionID &+= 1
        stopEngineAndRemoveTap()
        clearBufferedSamples()
        resetMeters()
        state = .failed(.interrupted("Audio hardware configuration changed."))
    }

    private func drainBufferedSamples() -> [Float] {
        bufferLock.withLock { data in
            let captured = data.samples
            data.samples.removeAll(keepingCapacity: false)
            data.hasReceivedFirstValidBuffer = false
            data.lastMeterUpdateTime = 0
            return captured
        }
    }

    private func clearBufferedSamples() {
        bufferLock.withLock { data in
            data.samples.removeAll(keepingCapacity: false)
            data.hasReceivedFirstValidBuffer = false
            data.lastMeterUpdateTime = 0
        }
    }

    private func resetMeters() {
        recordingDuration = 0
        currentRMS = 0
        currentPeak = 0
    }

    private static func defaultInputDeviceName() -> String? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propertySize,
            &deviceID
        )

        guard status == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }

        var cfName: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let nameStatus = AudioObjectGetPropertyData(
            deviceID,
            &nameAddress,
            0,
            nil,
            &nameSize,
            &cfName
        )

        if nameStatus == noErr, let resolvedName = cfName?.takeRetainedValue() {
            return resolvedName as String
        }

        return "Default Microphone"
    }
}

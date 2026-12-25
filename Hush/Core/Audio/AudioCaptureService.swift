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

/// Describes an available CoreAudio input device for microphone selection and fallback.
struct AudioInputDevice: Identifiable, Equatable, Hashable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let isBuiltIn: Bool
    let isDefault: Bool
}

/// Thread-safe sample accumulation state shared with the real-time audio tap.
struct CaptureBufferState: Sendable {
    var samples: [Float] = []
    var hasReceivedFirstValidBuffer: Bool = false
    var hasReceivedNonZeroAudio: Bool = false
    var zeroStreamSampleCount: Int = 0
    var lastMeterUpdateTime: CFAbsoluteTime = 0
    var pendingRMS: Float = 0
    var pendingPeak: Float = 0
}

/// Isolates non-Sendable `AVAudioEngine` lifecycle calls for serial off-`@MainActor` execution.
final class AudioEngineHandle: @unchecked Sendable {
    private let engine: AVAudioEngine?
    let observedObject: AnyObject?
    private let customStop: (@Sendable () -> Void)?

    init(engine: AVAudioEngine) {
        self.engine = engine
        self.observedObject = engine
        self.customStop = nil
    }

    init(observedObject: AnyObject?, onStop: @escaping @Sendable () -> Void) {
        self.engine = nil
        self.observedObject = observedObject
        self.customStop = onStop
    }

    func stopAndRemoveTap() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        } else {
            customStop?()
        }
    }
}

/// Isolates non-Sendable `AVAudioConverter` / `AVAudioFormat` instances per active tap.
/// `AVAudioEngine` invokes the tap callback serially on its internal render queue.
final class TapResamplingContext: @unchecked Sendable {
    var converter: AVAudioConverter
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
    typealias AudioAuthorizationChecker = @Sendable () -> AVAuthorizationStatus
    typealias EngineStarter = @Sendable (
        _ lock: OSAllocatedUnfairLock<CaptureBufferState>,
        _ onMeterUpdate: @escaping @Sendable (_ becameReady: Bool, _ duration: TimeInterval, _ rms: Float, _ peak: Float) -> Void
    ) throws -> (handle: AudioEngineHandle, deviceName: String)
    typealias DeviceEngineStarter = @Sendable (
        _ targetDevice: AudioInputDevice?,
        _ explicitDeviceID: AudioDeviceID?,
        _ lock: OSAllocatedUnfairLock<CaptureBufferState>,
        _ onMeterUpdate: @escaping @Sendable (_ becameReady: Bool, _ duration: TimeInterval, _ rms: Float, _ peak: Float) -> Void
    ) throws -> (handle: AudioEngineHandle, deviceName: String)

    nonisolated static let targetSampleRate: Double = 16_000
    nonisolated static let targetChannelCount: AVAudioChannelCount = 1
    nonisolated static let minimumDurationSeconds: TimeInterval = 0.3
    nonisolated static let minimumSampleCount: Int = 4_800
    nonisolated static let minimumRMSThreshold: Float = 0.0005 // -66 dBFS for quiet/Bluetooth HFP mics
    nonisolated static let zeroStreamPeakThreshold: Float = 1e-6
    nonisolated static let zeroStreamFallbackThresholdSeconds: TimeInterval = 0.65
    nonisolated static let maxRecordingSamples: Int = 16_000 * 60 * 30 // 30 minutes
    nonisolated static let meterUpdateIntervalSeconds: CFAbsoluteTime = 1.0 / 30.0
    nonisolated private static let initialSampleCapacity: Int = 16_000 * 10 // 10 seconds preallocation
    nonisolated private static let tapBufferSize: AVAudioFrameCount = 1_024

    var selectedInputDeviceUID: String? = nil
    private(set) var availableInputDevices: [AudioInputDevice] = []
    private(set) var state: AudioCaptureState = .idle
    private(set) var recordingDuration: TimeInterval = 0
    private(set) var currentRMS: Float = 0
    private(set) var currentPeak: Float = 0
    private(set) var hasReceivedAudioFrames: Bool = false
    private(set) var inputDeviceName: String = ""

    @ObservationIgnored
    private var engineHandle: AudioEngineHandle?

    @ObservationIgnored
    private let engineLifecycleQueue = DispatchQueue(
        label: "com.hyder.Hush.AudioEngineLifecycle",
        qos: .userInitiated
    )

    @ObservationIgnored
    private var configChangeTask: Task<Void, Never>?

    @ObservationIgnored
    private var configRestartTask: Task<Void, Never>?

    @ObservationIgnored
    private var zeroStreamFallbackTask: Task<Void, Never>?

    @ObservationIgnored
    private var activeInputDevice: AudioInputDevice?

    @ObservationIgnored
    private var hasFailedOverToBuiltIn: Bool = false

    @ObservationIgnored
    private let bufferLock = OSAllocatedUnfairLock(initialState: CaptureBufferState())

    @ObservationIgnored
    private var captureSessionID: UInt64 = 0

    @ObservationIgnored
    private let authorizationStatusProvider: AudioAuthorizationChecker

    @ObservationIgnored
    private let deviceEngineStarter: DeviceEngineStarter

    @ObservationIgnored
    private let inputDevicesProvider: @Sendable () -> [AudioInputDevice]

    @ObservationIgnored
    private let configChangeRetryDelay: Duration

    init(
        authorizationStatusProvider: @escaping AudioAuthorizationChecker = {
            AVCaptureDevice.authorizationStatus(for: .audio)
        },
        engineStarter: EngineStarter? = nil,
        deviceEngineStarter: DeviceEngineStarter? = nil,
        inputDevicesProvider: (@Sendable () -> [AudioInputDevice])? = nil,
        configChangeRetryDelay: Duration = .milliseconds(80)
    ) {
        self.authorizationStatusProvider = authorizationStatusProvider
        if let deviceEngineStarter {
            self.deviceEngineStarter = deviceEngineStarter
        } else if let engineStarter {
            self.deviceEngineStarter = { _, _, lock, onMeterUpdate in
                try engineStarter(lock, onMeterUpdate)
            }
        } else {
            self.deviceEngineStarter = { targetDevice, explicitDeviceID, lock, onMeterUpdate in
                try AudioCaptureService.createAndStartEngine(
                    targetDevice: targetDevice,
                    explicitDeviceID: explicitDeviceID,
                    lock: lock,
                    onMeterUpdate: onMeterUpdate
                )
            }
        }
        self.inputDevicesProvider = inputDevicesProvider ?? {
            AudioCaptureService.enumerateCoreAudioInputDevices()
        }
        self.configChangeRetryDelay = configChangeRetryDelay
        refreshInputDevices()
    }

    deinit {
        configChangeTask?.cancel()
        configRestartTask?.cancel()
        zeroStreamFallbackTask?.cancel()
    }

    /// Refreshes the list of available CoreAudio audio input devices.
    func refreshInputDevices() {
        availableInputDevices = inputDevicesProvider()
    }

    /// Returns a non-destructive copy of the buffered 16 kHz mono PCM samples for live streaming.
    func snapshotSamples() -> [Float] {
        bufferLock.withLock { $0.samples }
    }

    /// Creates and starts an `AVAudioEngine` session synchronously, transitioning to `.arming`.
    func startRecording() throws {
        let setup = try prepareForNewCaptureSession()
        let meterHandler = makeMeterUpdateHandler(forSession: setup.sessionID)
        let lock = bufferLock

        do {
            let (newHandle, deviceName) = try deviceEngineStarter(
                setup.targetDevice,
                setup.explicitDeviceID,
                lock,
                meterHandler
            )
            inputDeviceName = deviceName
            engineHandle = newHandle
            observeConfigurationChanges(for: newHandle.observedObject, sessionID: setup.sessionID)
        } catch let captureError as AudioCaptureError {
            handleStartFailure(captureError, sessionID: setup.sessionID)
            throw captureError
        } catch {
            let captureError = AudioCaptureError.interrupted(error.localizedDescription)
            handleStartFailure(captureError, sessionID: setup.sessionID)
            throw captureError
        }
    }

    /// Creates and starts `AVAudioEngine` off `@MainActor` so CoreAudio initialization never freezes the UI.
    func startRecordingAsync() async throws {
        let setup = try prepareForNewCaptureSession()
        let activeSessionID = setup.sessionID
        let targetDevice = setup.targetDevice
        let explicitDeviceID = setup.explicitDeviceID
        let meterHandler = makeMeterUpdateHandler(forSession: activeSessionID)
        let lock = bufferLock
        let queue = engineLifecycleQueue
        let starter = deviceEngineStarter

        let result: (handle: AudioEngineHandle, deviceName: String)
        do {
            result = try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    do {
                        let started = try starter(targetDevice, explicitDeviceID, lock, meterHandler)
                        continuation.resume(returning: started)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } catch let captureError as AudioCaptureError {
            handleStartFailure(captureError, sessionID: activeSessionID)
            throw captureError
        } catch {
            let captureError = AudioCaptureError.interrupted(error.localizedDescription)
            handleStartFailure(captureError, sessionID: activeSessionID)
            throw captureError
        }

        guard !Task.isCancelled,
              captureSessionID == activeSessionID,
              state == .arming || state == .recording else {
            let staleHandle = result.handle
            queue.async {
                staleHandle.stopAndRemoveTap()
            }
            if captureSessionID == activeSessionID {
                handleStartFailure(.interrupted("Audio capture cancelled before start completed."), sessionID: activeSessionID)
            }
            throw CancellationError()
        }

        inputDeviceName = result.deviceName
        engineHandle = result.handle
        observeConfigurationChanges(for: result.handle.observedObject, sessionID: activeSessionID)
    }

    /// Stops capture immediately, tears down `AVAudioEngine`, and validates the buffered PCM.
    func stopRecording() throws -> FinalizedAudio {
        let activeHandle = try beginStopping()
        engineLifecycleQueue.sync {
            activeHandle?.stopAndRemoveTap()
        }
        return try completeStop()
    }

    /// Stops capture and tears down `AVAudioEngine` off `@MainActor`, then validates the buffered PCM.
    func stopRecordingAsync() async throws -> FinalizedAudio {
        let activeHandle = try beginStopping()
        let queue = engineLifecycleQueue
        await withCheckedContinuation { continuation in
            queue.async {
                activeHandle?.stopAndRemoveTap()
                continuation.resume()
            }
        }
        return try completeStop()
    }

    /// Cancels any active capture, clears in-memory samples, and returns cleanly to `.idle`.
    func cancelRecording() {
        captureSessionID &+= 1
        stopEngineAndRemoveTap(synchronous: false)
        clearBufferedSamples()
        resetMeters()
        activeInputDevice = nil
        hasFailedOverToBuiltIn = false
        state = .cancelled
        state = .idle
    }

    /// `AppResource` teardown hook invoked on app termination.
    func stopAndCleanUp() {
        captureSessionID &+= 1
        stopEngineAndRemoveTap(synchronous: true)
        clearBufferedSamples()
        resetMeters()
        activeInputDevice = nil
        hasFailedOverToBuiltIn = false
        state = .idle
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

            let inputFormat = inputBuffer.format
            let converterInputFormat = tapContext.converter.inputFormat
            if inputFormat.sampleRate != converterInputFormat.sampleRate
                || inputFormat.channelCount != converterInputFormat.channelCount
                || inputFormat.commonFormat != converterInputFormat.commonFormat
                || inputFormat.isInterleaved != converterInputFormat.isInterleaved {
                if let replacementConverter = makeConverter(from: inputFormat, to: tapContext.targetFormat) {
                    tapContext.converter = replacementConverter
                }
            }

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

            let snapshot: (becameReady: Bool, shouldEmitMeters: Bool, duration: TimeInterval, rms: Float, peak: Float) = lock.withLock { data in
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

                if !data.hasReceivedNonZeroAudio {
                    if peak > zeroStreamPeakThreshold {
                        data.hasReceivedNonZeroAudio = true
                        data.zeroStreamSampleCount = 0
                    } else {
                        data.zeroStreamSampleCount += resampled.count
                    }
                }

                data.pendingRMS = max(data.pendingRMS, rms)
                data.pendingPeak = max(data.pendingPeak, peak)

                let crossedZeroThreshold = !data.hasReceivedNonZeroAudio
                    && Double(data.zeroStreamSampleCount) / targetSampleRate >= zeroStreamFallbackThresholdSeconds
                let shouldEmit = becameReady
                    || crossedZeroThreshold
                    || (now - data.lastMeterUpdateTime >= meterUpdateIntervalSeconds)
                let emittedRMS = data.pendingRMS
                let emittedPeak = data.pendingPeak
                if shouldEmit {
                    data.lastMeterUpdateTime = now
                    data.pendingRMS = 0
                    data.pendingPeak = 0
                }

                let duration = Double(data.samples.count) / targetSampleRate
                return (becameReady, shouldEmit, duration, emittedRMS, emittedPeak)
            }

            guard snapshot.shouldEmitMeters else { return }
            onMeterUpdate(snapshot.becameReady, snapshot.duration, snapshot.rms, snapshot.peak)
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

        let inputFormat = inputBuffer.format
        if inputFormat.sampleRate == targetFormat.sampleRate,
           inputFormat.channelCount == targetFormat.channelCount,
           inputFormat.commonFormat == targetFormat.commonFormat,
           !inputFormat.isInterleaved,
           let channelData = inputBuffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: channelData, count: Int(inputBuffer.frameLength)))
        }

        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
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

    /// Validates duration (`>= 0.3 s` / `4,800` samples) and signal level (`RMS >= 0.0005`).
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

    /// Selects the preferred built-in input device, preferring the system default if built-in.
    nonisolated static func preferredBuiltInDevice(from devices: [AudioInputDevice]) -> AudioInputDevice? {
        let builtInDevices = devices.filter(\.isBuiltIn)
        return builtInDevices.first(where: \.isDefault) ?? builtInDevices.first
    }

    /// Resolves the target input device for a capture session given user selection and fallback state.
    nonisolated static func resolveTargetInputDevice(
        from devices: [AudioInputDevice],
        selectedUID: String?,
        preferBuiltIn: Bool = false
    ) -> AudioInputDevice? {
        if preferBuiltIn {
            return preferredBuiltInDevice(from: devices)
        }
        if let selectedUID, !selectedUID.isEmpty,
           let matched = devices.first(where: { $0.uid == selectedUID }) {
            return matched
        }
        return devices.first(where: \.isDefault) ?? devices.first
    }

    /// Determines whether an active capture should fail over mid-stream from a silent non-built-in device.
    nonisolated static func shouldTriggerZeroStreamFallback(
        isAutomaticMode: Bool,
        activeDevice: AudioInputDevice?,
        hasFailedOverToBuiltIn: Bool,
        hasReceivedNonZeroAudio: Bool,
        zeroStreamSeconds: TimeInterval,
        availableDevices: [AudioInputDevice]
    ) -> Bool {
        guard isAutomaticMode,
              !hasFailedOverToBuiltIn,
              !hasReceivedNonZeroAudio,
              let activeDevice,
              !activeDevice.isBuiltIn,
              zeroStreamSeconds >= zeroStreamFallbackThresholdSeconds else {
            return false
        }
        return preferredBuiltInDevice(from: availableDevices) != nil
    }

    /// Returns `true` if the default output, default input, or any connected CoreAudio device uses Bluetooth transport.
    nonisolated static func isBluetoothAudioDeviceConnected() -> Bool {
        let candidateIDs: [AudioDeviceID] = [
            defaultOutputDeviceID(),
            defaultInputDeviceID()
        ] + allCoreAudioDeviceIDs()

        var checked = Set<AudioDeviceID>()
        for deviceID in candidateIDs where deviceID != kAudioObjectUnknown && checked.insert(deviceID).inserted {
            let transport = uint32Property(deviceID: deviceID, selector: kAudioDevicePropertyTransportType)
            if isBluetoothTransport(transport) {
                return true
            }
        }
        return false
    }

    /// Returns the `AudioDeviceID` of the built-in microphone (transport `kAudioDeviceTransportTypeBuiltIn` with input channels > 0), preferring the default input if it is built-in.
    nonisolated static func builtInMicrophoneDeviceID() -> AudioDeviceID? {
        let defaultID = defaultInputDeviceID()
        var fallbackID: AudioDeviceID?

        for deviceID in allCoreAudioDeviceIDs() where deviceID != kAudioObjectUnknown {
            let transport = uint32Property(deviceID: deviceID, selector: kAudioDevicePropertyTransportType)
            guard transport == kAudioDeviceTransportTypeBuiltIn,
                  deviceInputChannelCount(deviceID) > 0 else {
                continue
            }
            if deviceID == defaultID {
                return deviceID
            }
            if fallbackID == nil {
                fallbackID = deviceID
            }
        }
        return fallbackID
    }

    // MARK: - Private Helpers

    private var isAutomaticInputMode: Bool {
        selectedInputDeviceUID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }

    private func resolveCaptureTarget(
        from devices: [AudioInputDevice],
        preferBuiltIn: Bool
    ) -> (targetDevice: AudioInputDevice?, explicitDeviceID: AudioDeviceID?) {
        let trimmedSelectedUID = selectedInputDeviceUID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedUID = (trimmedSelectedUID?.isEmpty == false) ? trimmedSelectedUID : nil
        let target = Self.resolveTargetInputDevice(
            from: devices,
            selectedUID: normalizedUID,
            preferBuiltIn: preferBuiltIn
        )

        let explicitDeviceID: AudioDeviceID?
        if preferBuiltIn {
            explicitDeviceID = target?.id
        } else if let normalizedUID, let target, target.uid == normalizedUID {
            explicitDeviceID = target.id
        } else {
            explicitDeviceID = nil
        }

        return (target, explicitDeviceID)
    }

    private func prepareForNewCaptureSession() throws -> (
        sessionID: UInt64,
        targetDevice: AudioInputDevice?,
        explicitDeviceID: AudioDeviceID?
    ) {
        switch state {
        case .arming, .recording, .finalizing:
            throw AudioCaptureError.alreadyRecording
        case .idle, .cancelled, .failed:
            break
        }

        guard authorizationStatusProvider() == .authorized else {
            state = .failed(.permissionDenied)
            throw AudioCaptureError.permissionDenied
        }

        stopEngineAndRemoveTap(synchronous: false)

        captureSessionID &+= 1
        let activeSessionID = captureSessionID

        refreshInputDevices()
        hasFailedOverToBuiltIn = false
        let target = resolveCaptureTarget(from: availableInputDevices, preferBuiltIn: false)
        activeInputDevice = target.targetDevice

        bufferLock.withLock { bufferState in
            bufferState.samples.removeAll(keepingCapacity: true)
            bufferState.samples.reserveCapacity(Self.initialSampleCapacity)
            bufferState.hasReceivedFirstValidBuffer = false
            bufferState.hasReceivedNonZeroAudio = false
            bufferState.zeroStreamSampleCount = 0
            bufferState.lastMeterUpdateTime = 0
            bufferState.pendingRMS = 0
            bufferState.pendingPeak = 0
        }

        resetMeters()
        state = .arming
        return (activeSessionID, target.targetDevice, target.explicitDeviceID)
    }

    private func makeMeterUpdateHandler(
        forSession activeSessionID: UInt64
    ) -> @Sendable (_ becameReady: Bool, _ duration: TimeInterval, _ rms: Float, _ peak: Float) -> Void {
        { [weak self] becameReady, duration, rms, peak in
            Task { @MainActor [weak self] in
                guard let self, self.captureSessionID == activeSessionID else { return }
                if becameReady {
                    self.hasReceivedAudioFrames = true
                    if self.state == .arming {
                        self.state = .recording
                    }
                }
                guard self.state == .arming || self.state == .recording else { return }
                self.recordingDuration = max(self.recordingDuration, duration)
                self.currentRMS = rms
                self.currentPeak = peak

                if peak > Self.zeroStreamPeakThreshold {
                    self.bufferLock.withLock { data in
                        data.hasReceivedNonZeroAudio = true
                        data.zeroStreamSampleCount = 0
                    }
                    return
                }

                let streamSnapshot = self.bufferLock.withLock { data in
                    (
                        hasReceivedNonZeroAudio: data.hasReceivedNonZeroAudio,
                        zeroStreamSeconds: Double(data.zeroStreamSampleCount) / Self.targetSampleRate
                    )
                }

                if Self.shouldTriggerZeroStreamFallback(
                    isAutomaticMode: self.isAutomaticInputMode,
                    activeDevice: self.activeInputDevice,
                    hasFailedOverToBuiltIn: self.hasFailedOverToBuiltIn,
                    hasReceivedNonZeroAudio: streamSnapshot.hasReceivedNonZeroAudio,
                    zeroStreamSeconds: streamSnapshot.zeroStreamSeconds,
                    availableDevices: self.availableInputDevices
                ) {
                    self.triggerZeroStreamFallback(forSession: activeSessionID)
                }
            }
        }
    }

    private func triggerZeroStreamFallback(forSession sessionID: UInt64) {
        guard captureSessionID == sessionID,
              state == .arming || state == .recording,
              !hasFailedOverToBuiltIn,
              zeroStreamFallbackTask == nil else {
            return
        }

        refreshInputDevices()
        guard let builtInDevice = Self.preferredBuiltInDevice(from: availableInputDevices) else {
            return
        }

        hasFailedOverToBuiltIn = true
        configChangeTask?.cancel()
        configChangeTask = nil
        configRestartTask?.cancel()
        configRestartTask = nil

        let oldHandle = engineHandle
        engineHandle = nil

        let meterHandler = makeMeterUpdateHandler(forSession: sessionID)
        let lock = bufferLock
        let queue = engineLifecycleQueue
        let starter = deviceEngineStarter

        zeroStreamFallbackTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let result: Result<(handle: AudioEngineHandle, deviceName: String), Error> =
                await withCheckedContinuation { continuation in
                    queue.async {
                        oldHandle?.stopAndRemoveTap()

                        // Clear only the pure-zero lead-in once the silent external tap has stopped.
                        lock.withLock { data in
                            if !data.hasReceivedNonZeroAudio {
                                data.samples.removeAll(keepingCapacity: true)
                                data.zeroStreamSampleCount = 0
                                data.lastMeterUpdateTime = 0
                                data.pendingRMS = 0
                                data.pendingPeak = 0
                            }
                        }

                        do {
                            let started = try starter(builtInDevice, builtInDevice.id, lock, meterHandler)
                            continuation.resume(returning: .success(started))
                        } catch {
                            continuation.resume(returning: .failure(error))
                        }
                    }
                }

            if self.captureSessionID == sessionID {
                self.zeroStreamFallbackTask = nil
            }

            switch result {
            case .success(let started):
                guard !Task.isCancelled,
                      self.captureSessionID == sessionID,
                      self.state == .arming || self.state == .recording else {
                    let staleHandle = started.handle
                    queue.async {
                        staleHandle.stopAndRemoveTap()
                    }
                    return
                }

                self.activeInputDevice = builtInDevice
                self.inputDeviceName = started.deviceName
                self.engineHandle = started.handle
                self.observeConfigurationChanges(for: started.handle.observedObject, sessionID: sessionID)

            case .failure(let error):
                guard !Task.isCancelled,
                      self.captureSessionID == sessionID,
                      self.state == .arming || self.state == .recording else {
                    return
                }
                let captureError = (error as? AudioCaptureError) ?? .interrupted(error.localizedDescription)
                self.handleStartFailure(captureError, sessionID: sessionID)
            }
        }
    }

    private func handleStartFailure(_ error: AudioCaptureError, sessionID: UInt64) {
        guard captureSessionID == sessionID else { return }
        captureSessionID &+= 1
        stopEngineAndRemoveTap(synchronous: false)
        clearBufferedSamples()
        resetMeters()
        activeInputDevice = nil
        hasFailedOverToBuiltIn = false
        if case .microphoneUnavailable = error {
            inputDeviceName = ""
        }
        state = .failed(error)
    }

    private func beginStopping() throws -> AudioEngineHandle? {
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
        configChangeTask?.cancel()
        configChangeTask = nil
        configRestartTask?.cancel()
        configRestartTask = nil
        zeroStreamFallbackTask?.cancel()
        zeroStreamFallbackTask = nil

        let activeHandle = engineHandle
        engineHandle = nil
        return activeHandle
    }

    private func completeStop() throws -> FinalizedAudio {
        guard state == .finalizing else {
            throw AudioCaptureError.interrupted("Audio capture was cancelled.")
        }

        let samples = drainBufferedSamples()
        resetMeters()
        activeInputDevice = nil
        hasFailedOverToBuiltIn = false

        do {
            let finalized = try Self.finalizeSamples(samples)
            state = .idle
            return finalized
        } catch let error as AudioCaptureError {
            state = .failed(error)
            throw error
        }
    }

    nonisolated private static func setInputDeviceID(_ deviceID: AudioDeviceID, on inputNode: AVAudioInputNode) throws {
        if #available(macOS 27.0, *) {
            try inputNode.withAUAudioUnit { auAudioUnit in
                try auAudioUnit.setDeviceID(deviceID)
            }
        } else {
            try inputNode.auAudioUnit.setDeviceID(deviceID)
        }
    }

    nonisolated private static func createAndStartEngine(
        targetDevice: AudioInputDevice?,
        explicitDeviceID: AudioDeviceID?,
        lock: OSAllocatedUnfairLock<CaptureBufferState>,
        onMeterUpdate: @escaping @Sendable (_ becameReady: Bool, _ duration: TimeInterval, _ rms: Float, _ peak: Float) -> Void
    ) throws -> (AudioEngineHandle, String) {
        let deviceName: String
        if let targetDevice {
            deviceName = targetDevice.name
        } else if let fallbackName = defaultInputDeviceName() {
            deviceName = fallbackName
        } else {
            throw AudioCaptureError.microphoneUnavailable
        }

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode

        if let explicitDeviceID {
            do {
                try setInputDeviceID(explicitDeviceID, on: inputNode)
            } catch {
                throw AudioCaptureError.interrupted(
                    "Unable to select audio input device: \(error.localizedDescription)"
                )
            }
        }

        let inputFormat = inputNode.inputFormat(forBus: 0)
        let outputFormat = inputNode.outputFormat(forBus: 0)
        let hardwareFormat = (inputFormat.sampleRate > 0 && inputFormat.channelCount > 0)
            ? inputFormat
            : outputFormat

        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw AudioCaptureError.formatMismatch(
                "Invalid hardware format (\(hardwareFormat.sampleRate) Hz, \(hardwareFormat.channelCount) ch)."
            )
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: targetChannelCount,
            interleaved: false
        ) else {
            throw AudioCaptureError.formatMismatch("Unable to construct 16 kHz mono Float32 format.")
        }

        guard let converter = makeConverter(from: hardwareFormat, to: targetFormat) else {
            throw AudioCaptureError.formatMismatch(
                "Unable to create converter from \(hardwareFormat.sampleRate) Hz / \(hardwareFormat.channelCount) ch."
            )
        }

        let tapContext = TapResamplingContext(converter: converter, targetFormat: targetFormat)
        installResamplingTap(
            on: inputNode,
            bufferSize: tapBufferSize,
            format: hardwareFormat,
            tapContext: tapContext,
            lock: lock,
            onMeterUpdate: onMeterUpdate
        )

        newEngine.prepare()

        do {
            try newEngine.start()
            return (AudioEngineHandle(engine: newEngine), deviceName)
        } catch {
            inputNode.removeTap(onBus: 0)
            newEngine.stop()
            throw AudioCaptureError.interrupted(error.localizedDescription)
        }
    }

    nonisolated private static func makeConverter(
        from sourceFormat: AVAudioFormat,
        to targetFormat: AVAudioFormat
    ) -> AVAudioConverter? {
        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            return nil
        }
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
        return converter
    }

    private func stopEngineAndRemoveTap(synchronous: Bool) {
        configChangeTask?.cancel()
        configChangeTask = nil
        configRestartTask?.cancel()
        configRestartTask = nil
        zeroStreamFallbackTask?.cancel()
        zeroStreamFallbackTask = nil

        guard let activeHandle = engineHandle else { return }
        engineHandle = nil
        if synchronous {
            engineLifecycleQueue.sync {
                activeHandle.stopAndRemoveTap()
            }
        } else {
            engineLifecycleQueue.async {
                activeHandle.stopAndRemoveTap()
            }
        }
    }

    private func observeConfigurationChanges(for targetObject: AnyObject?, sessionID: UInt64) {
        configChangeTask?.cancel()
        guard let targetObject else {
            configChangeTask = nil
            return
        }
        let notifications = AsyncStream<Void> { continuation in
            nonisolated(unsafe) let token = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: targetObject,
                queue: nil
            ) { _ in
                continuation.yield()
                continuation.finish()
            }
            continuation.onTermination = { _ in
                NotificationCenter.default.removeObserver(token)
            }
        }
        configChangeTask = Task { @MainActor [weak self] in
            for await _ in notifications {
                guard !Task.isCancelled else { break }
                self?.handleConfigurationChange(forSession: sessionID)
                break
            }
        }
    }

    private func handleConfigurationChange(forSession sessionID: UInt64) {
        guard captureSessionID == sessionID else { return }
        guard state == .arming || state == .recording else { return }

        configChangeTask?.cancel()
        configChangeTask = nil
        configRestartTask?.cancel()

        let oldHandle = engineHandle
        engineHandle = nil

        let meterHandler = makeMeterUpdateHandler(forSession: sessionID)
        let lock = bufferLock
        let queue = engineLifecycleQueue
        let starter = deviceEngineStarter
        let retryDelay = configChangeRetryDelay

        refreshInputDevices()
        let resolvedTarget = resolveCaptureTarget(
            from: availableInputDevices,
            preferBuiltIn: hasFailedOverToBuiltIn
        )
        activeInputDevice = resolvedTarget.targetDevice
        let targetDevice = resolvedTarget.targetDevice
        let explicitDeviceID = resolvedTarget.explicitDeviceID

        configRestartTask = Task { @MainActor [weak self] in
            guard let self else { return }

            var lastError: AudioCaptureError?
            restartLoop: for attempt in 0..<2 {
                if attempt > 0 {
                    if retryDelay > .zero {
                        try? await Task.sleep(for: retryDelay)
                    }
                    guard !Task.isCancelled,
                          self.captureSessionID == sessionID,
                          self.state == .arming || self.state == .recording else {
                        return
                    }
                }

                let handleToStop = attempt == 0 ? oldHandle : nil
                let attemptResult: Result<(handle: AudioEngineHandle, deviceName: String), Error> =
                    await withCheckedContinuation { continuation in
                        queue.async {
                            handleToStop?.stopAndRemoveTap()
                            do {
                                let started = try starter(targetDevice, explicitDeviceID, lock, meterHandler)
                                continuation.resume(returning: .success(started))
                            } catch {
                                continuation.resume(returning: .failure(error))
                            }
                        }
                    }

                switch attemptResult {
                case .success(let started):
                    guard !Task.isCancelled,
                          self.captureSessionID == sessionID,
                          self.state == .arming || self.state == .recording else {
                        let staleHandle = started.handle
                        queue.async {
                            staleHandle.stopAndRemoveTap()
                        }
                        return
                    }
                    self.inputDeviceName = started.deviceName
                    self.engineHandle = started.handle
                    self.configRestartTask = nil
                    self.observeConfigurationChanges(for: started.handle.observedObject, sessionID: sessionID)
                    return

                case .failure(let error):
                    let captureError = (error as? AudioCaptureError) ?? .interrupted(error.localizedDescription)
                    lastError = captureError
                    if case .microphoneUnavailable = captureError {
                        break restartLoop
                    }
                }
            }

            if self.captureSessionID == sessionID {
                self.configRestartTask = nil
            }
            guard !Task.isCancelled,
                  self.captureSessionID == sessionID,
                  self.state == .arming || self.state == .recording else {
                return
            }
            self.handleStartFailure(
                lastError ?? .interrupted("Audio hardware configuration changed."),
                sessionID: sessionID
            )
        }
    }

    private func drainBufferedSamples() -> [Float] {
        bufferLock.withLock { data in
            let captured = data.samples
            data.samples.removeAll(keepingCapacity: false)
            data.hasReceivedFirstValidBuffer = false
            data.hasReceivedNonZeroAudio = false
            data.zeroStreamSampleCount = 0
            data.lastMeterUpdateTime = 0
            data.pendingRMS = 0
            data.pendingPeak = 0
            return captured
        }
    }

    private func clearBufferedSamples() {
        bufferLock.withLock { data in
            data.samples.removeAll(keepingCapacity: false)
            data.hasReceivedFirstValidBuffer = false
            data.hasReceivedNonZeroAudio = false
            data.zeroStreamSampleCount = 0
            data.lastMeterUpdateTime = 0
            data.pendingRMS = 0
            data.pendingPeak = 0
        }
    }

    private func resetMeters() {
        recordingDuration = 0
        currentRMS = 0
        currentPeak = 0
        hasReceivedAudioFrames = false
    }

    nonisolated private static func enumerateCoreAudioInputDevices() -> [AudioInputDevice] {
        let defaultDeviceID = defaultInputDeviceID()

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            0,
            nil,
            &dataSize
        )
        guard sizeStatus == noErr, dataSize > 0 else {
            return []
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: deviceCount)
        let listStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            0,
            nil,
            &dataSize,
            &deviceIDs
        )
        guard listStatus == noErr else {
            return []
        }

        var devices: [AudioInputDevice] = []
        devices.reserveCapacity(deviceIDs.count)

        for deviceID in deviceIDs where deviceID != kAudioObjectUnknown {
            guard deviceHasInputStreams(deviceID),
                  let uid = stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID),
                  !uid.isEmpty else {
                continue
            }

            let name = stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName)
                ?? "Microphone \(deviceID)"
            let transportType = uint32Property(deviceID: deviceID, selector: kAudioDevicePropertyTransportType)
            let isBuiltIn = (transportType == kAudioDeviceTransportTypeBuiltIn)
            let isDefault = (deviceID == defaultDeviceID && defaultDeviceID != kAudioObjectUnknown)

            devices.append(
                AudioInputDevice(
                    id: deviceID,
                    uid: uid,
                    name: name,
                    isBuiltIn: isBuiltIn,
                    isDefault: isDefault
                )
            )
        }

        return devices.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault && !rhs.isDefault
            }
            if lhs.isBuiltIn != rhs.isBuiltIn {
                return lhs.isBuiltIn && !rhs.isBuiltIn
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    nonisolated private static func defaultInputDeviceID() -> AudioDeviceID {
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
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    nonisolated private static func deviceHasInputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamSize: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &streamSize)
        return status == noErr && streamSize > 0
    }

    nonisolated private static func stringProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var cfValue: Unmanaged<CFString>?
        var propertySize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &propertySize, &cfValue)
        guard status == noErr, let value = cfValue?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }

    nonisolated private static func uint32Property(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> UInt32? {
        var value: UInt32 = 0
        var propertySize = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &propertySize, &value)
        return status == noErr ? value : nil
    }

    nonisolated private static func allCoreAudioDeviceIDs() -> [AudioDeviceID] {
        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            0,
            nil,
            &dataSize
        )
        guard sizeStatus == noErr, dataSize > 0 else {
            return []
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: deviceCount)
        let listStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            0,
            nil,
            &dataSize,
            &deviceIDs
        )
        return listStatus == noErr ? deviceIDs : []
    }

    nonisolated private static func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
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
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    nonisolated private static func deviceInputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        guard sizeStatus == noErr, dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }

        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPointer)
        guard status == noErr else {
            return 0
        }

        let bufferListPointer = rawPointer.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferListPointer)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    nonisolated private static func isBluetoothTransport(_ transportType: UInt32?) -> Bool {
        guard let transportType else { return false }
        return transportType == kAudioDeviceTransportTypeBluetooth
            || transportType == kAudioDeviceTransportTypeBluetoothLE
    }

    nonisolated private static func defaultInputDeviceName() -> String? {
        let deviceID = defaultInputDeviceID()
        guard deviceID != kAudioObjectUnknown else {
            return nil
        }
        return stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName) ?? "Default Microphone"
    }
}

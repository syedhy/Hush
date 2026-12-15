import SwiftUI

/// Diagnostic view for testing Phase 2 (permissions & audio capture) and Phase 3 (local model & ASR).
struct DiagnosticsView: View {
    let appState: AppState

    @State private var lastAudioMetrics: AudioMetrics?
    @State private var lastTranscription: TranscriptionResult?
    @State private var lastErrorMessage: String?

    private var permissions: PermissionsService { appState.permissionsService }
    private var capture: AudioCaptureService { appState.audioCaptureService }
    private var modelManager: ModelManager { appState.modelManager }
    private var modelInfo: SpeechModelInfo { appState.speechEngine.modelInfo }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                permissionsSection
                modelSection
                captureAndTranscriptionSection
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .navigationTitle("Speech Diagnostics")
        .task {
            permissions.refreshMicrophoneStatus()
            _ = modelManager.checkLocalAvailability()
            await appState.loadSpeechModelsIfReady()
        }
    }

    // MARK: - 1. Permissions

    private var permissionsSection: some View {
        GroupBox("1. Microphone Permission") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Status")
                        .foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(
                        label: microphoneStatusLabel,
                        color: microphoneStatusColor
                    )
                }

                HStack(spacing: 10) {
                    Button("Request Permission") {
                        Task {
                            _ = await permissions.requestMicrophonePermission()
                        }
                    }
                    .disabled(permissions.microphoneStatus == .authorized)

                    Button("Open System Settings") {
                        permissions.openMicrophoneSystemSettings()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        }
    }

    // MARK: - 2. Local Model

    private var modelSection: some View {
        GroupBox("2. Local Speech Model") {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Model")
                            .foregroundStyle(.secondary)
                        Text("\(modelInfo.displayName) (\(formattedSize(modelInfo.approximateSizeBytes)))")
                    }
                    GridRow {
                        Text("License")
                            .foregroundStyle(.secondary)
                        Text(modelInfo.license)
                    }
                    GridRow {
                        Text("Languages")
                            .foregroundStyle(.secondary)
                        Text(modelInfo.languagesSummary)
                    }
                    GridRow {
                        Text("Storage State")
                            .foregroundStyle(.secondary)
                        Text(modelManagerStateLabel)
                            .monospacedDigit()
                    }
                    GridRow {
                        Text("Engine State")
                            .foregroundStyle(.secondary)
                        StatusPill(label: speechEngineStateLabel, color: speechEngineStateColor)
                    }
                }

                if case let .downloading(progress, _) = modelManager.state {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                }

                HStack(spacing: 10) {
                    if isDownloadingModels {
                        Button("Cancel Download") {
                            modelManager.cancelDownload()
                        }
                    } else {
                        Button("Download Model") {
                            lastErrorMessage = nil
                            Task {
                                do {
                                    try await modelManager.ensureModelsAvailable()
                                    await appState.loadSpeechModelsIfReady()
                                } catch is CancellationError {
                                    // Cancelled intentionally.
                                } catch {
                                    lastErrorMessage = error.localizedDescription
                                }
                            }
                        }
                        .disabled(isModelsReadyOnDisk)
                    }

                    Button("Load Model") {
                        lastErrorMessage = nil
                        Task {
                            do {
                                try await appState.loadSpeechModels()
                            } catch {
                                lastErrorMessage = error.localizedDescription
                            }
                        }
                    }
                    .disabled(!isModelsReadyOnDisk || isEngineLoadingOrReadyOrTranscribing)

                    Button("Unload") {
                        Task {
                            await appState.unloadSpeechModels()
                        }
                    }
                    .disabled(!isEngineReady)

                    Button("Delete Model", role: .destructive) {
                        lastErrorMessage = nil
                        Task {
                            await appState.unloadSpeechModels()
                            do {
                                try modelManager.deleteModels()
                            } catch {
                                lastErrorMessage = error.localizedDescription
                            }
                        }
                    }
                    .disabled(!isModelsReadyOnDisk && !isDownloadingModels)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        }
    }

    // MARK: - 3. Audio Capture & Local Transcription

    private var captureAndTranscriptionSection: some View {
        GroupBox("3. Audio Capture & Local Transcription") {
            VStack(alignment: .leading, spacing: 14) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Capture State")
                            .foregroundStyle(.secondary)
                        StatusPill(label: captureStateLabel, color: captureStateColor)
                    }
                    GridRow {
                        Text("Duration")
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f s", capture.recordingDuration))
                            .monospacedDigit()
                    }
                    GridRow {
                        Text("Input Device")
                            .foregroundStyle(.secondary)
                        Text(capture.inputDeviceName.isEmpty ? "Default System Input" : capture.inputDeviceName)
                    }
                    GridRow {
                        Text("Input Level")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("RMS")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .leading)
                                ProgressView(value: Double(min(capture.currentRMS * 5.0, 1.0)), total: 1.0)
                                Text(String(format: "%.4f", capture.currentRMS))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 8) {
                                Text("Peak")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .leading)
                                ProgressView(value: Double(min(capture.currentPeak, 1.0)), total: 1.0)
                                Text(String(format: "%.4f", capture.currentPeak))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button("Record") {
                        startRecording()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isRecordingActive || !permissions.isMicrophoneAuthorized)

                    Button("Stop & Transcribe") {
                        stopAndTranscribe()
                    }
                    .disabled(!isRecordingActive)

                    Button("Cancel", role: .cancel) {
                        capture.cancelRecording()
                        lastErrorMessage = nil
                    }
                    .disabled(!isRecordingActive)
                }

                if let lastErrorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(lastErrorMessage)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if let metrics = lastAudioMetrics {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Finalized Audio (in-memory buffer discarded)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 16) {
                            Label(String(format: "%.2f s", metrics.duration), systemImage: "timer")
                            Label("\(Int(metrics.sampleRate)) Hz", systemImage: "waveform")
                            Label("\(metrics.sampleCount) samples", systemImage: "number")
                            Label(String(format: "RMS %.4f", metrics.rms), systemImage: "speaker.wave.2")
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }

                if let result = lastTranscription {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Transcript")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Text(result.text.isEmpty ? "(No speech detected)" : result.text)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        HStack(spacing: 16) {
                            Text(String(format: "Inference: %.3f s", result.inferenceDuration))
                            Text(String(format: "RTFx: %.1fx", result.rtfx))
                            Text(String(format: "VAD Trimmed: %.2f s", result.vadTrimmedDuration))
                            Text("Speech: \(result.speechDetected ? "Yes" : "No")")
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        }
    }

    // MARK: - Actions

    private func startRecording() {
        lastErrorMessage = nil
        lastAudioMetrics = nil
        lastTranscription = nil

        guard permissions.isMicrophoneAuthorized else {
            lastErrorMessage = "Microphone permission is required. Click Request Permission or Open System Settings."
            return
        }

        do {
            try capture.startRecording()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    private func stopAndTranscribe() {
        lastErrorMessage = nil
        lastTranscription = nil

        let finalized: FinalizedAudio
        do {
            finalized = try capture.stopRecording()
        } catch {
            lastErrorMessage = error.localizedDescription
            return
        }

        lastAudioMetrics = AudioMetrics(
            duration: finalized.duration,
            sampleRate: finalized.sampleRate,
            sampleCount: finalized.samples.count,
            rms: finalized.rms
        )

        guard isEngineReady else {
            lastErrorMessage = "Audio captured (\(String(format: "%.2fs", finalized.duration))), but the speech model is not loaded. Download and Load the model to transcribe."
            return
        }

        let request = TranscriptionRequest(
            samples: finalized.samples,
            sampleRate: finalized.sampleRate
        )

        Task {
            do {
                let result = try await appState.transcribe(request)
                lastTranscription = result
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Derived Labels & Flags

    private var microphoneStatusLabel: String {
        switch permissions.microphoneStatus {
        case .authorized:
            return "Granted"
        case .notDetermined:
            return "Not Requested"
        case .denied:
            return "Denied"
        case .restricted:
            return "Restricted"
        }
    }

    private var microphoneStatusColor: Color {
        switch permissions.microphoneStatus {
        case .authorized:
            return .green
        case .notDetermined:
            return .orange
        case .denied, .restricted:
            return .red
        }
    }

    private var modelManagerStateLabel: String {
        switch modelManager.state {
        case .idle:
            return "Not Downloaded"
        case .checking:
            return "Checking…"
        case let .downloading(progress, currentFile):
            let pct = Int((progress * 100).rounded())
            return "Downloading \(pct)% (\(currentFile))"
        case .verifying:
            return "Verifying checksums…"
        case .ready:
            return "Ready"
        case let .failed(reason):
            return "Failed: \(reason)"
        }
    }

    private var isDownloadingModels: Bool {
        if case .downloading = modelManager.state { return true }
        if case .verifying = modelManager.state { return true }
        return false
    }

    private var isModelsReadyOnDisk: Bool {
        if case .ready = modelManager.state { return true }
        return false
    }

    private var speechEngineStateLabel: String {
        switch appState.speechEngineState {
        case .unloaded:
            return "Unloaded"
        case .loading:
            return "Loading…"
        case .ready:
            return "Ready"
        case .transcribing:
            return "Transcribing…"
        case let .failed(reason):
            return "Failed: \(reason)"
        }
    }

    private var speechEngineStateColor: Color {
        switch appState.speechEngineState {
        case .unloaded:
            return .secondary
        case .loading, .transcribing:
            return .blue
        case .ready:
            return .green
        case .failed:
            return .red
        }
    }

    private var isEngineReady: Bool {
        if case .ready = appState.speechEngineState { return true }
        return false
    }

    private var isEngineLoadingOrReadyOrTranscribing: Bool {
        switch appState.speechEngineState {
        case .loading, .ready, .transcribing:
            return true
        case .unloaded, .failed:
            return false
        }
    }

    private var captureStateLabel: String {
        switch capture.state {
        case .idle:
            return "Idle"
        case .arming:
            return "Arming…"
        case .recording:
            return "Recording"
        case .finalizing:
            return "Finalizing…"
        case .cancelled:
            return "Cancelled"
        case let .failed(error):
            return "Failed: \(error.localizedDescription)"
        }
    }

    private var captureStateColor: Color {
        switch capture.state {
        case .idle, .cancelled:
            return .secondary
        case .arming, .finalizing:
            return .orange
        case .recording:
            return .red
        case .failed:
            return .red
        }
    }

    private var isRecordingActive: Bool {
        switch capture.state {
        case .arming, .recording, .finalizing:
            return true
        case .idle, .cancelled, .failed:
            return false
        }
    }

    private func formattedSize(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576.0
        return String(format: "%.0f MB", mb)
    }
}

private struct AudioMetrics: Equatable {
    let duration: TimeInterval
    let sampleRate: Double
    let sampleCount: Int
    let rms: Float
}

private struct StatusPill: View {
    let label: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.background, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(.separator, lineWidth: 0.5)
        )
    }
}

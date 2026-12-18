import SwiftUI

/// Plain-English microphone tester and on-device voice model management view.
struct DiagnosticsView: View {
    @Bindable var appState: AppState

    @State private var lastTestSummary: MicTestSummary?
    @State private var lastTranscription: TranscriptionResult?
    @State private var lastErrorMessage: String?
    @State private var copiedTranscriptFeedback = false
    @State private var isStartingOrStopping = false

    private var permissions: PermissionsService { appState.permissionsService }
    private var capture: AudioCaptureService { appState.audioCaptureService }
    private var modelManager: ModelManager { appState.modelManager }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                micTesterCard
                voiceModelCard
            }
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 26)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Test Mic")
        .task {
            permissions.refreshAllStatuses()
            capture.refreshInputDevices()
            _ = modelManager.checkLocalAvailability()
            await appState.loadSpeechModelsIfReady()
        }
    }

    // MARK: - Plain-English Mic Tester Card

    private var micTesterCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.and.mic")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)

                    Text("Test Your Microphone")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Spacer(minLength: 8)

                    StatusPill(
                        label: captureStateLabel,
                        color: captureStateColor,
                        isPulsing: isRecordingActive
                    )
                }

                // Microphone selector bound to appState.selectedInputDeviceUID
                MicrophoneSelectorRow(appState: appState)

                // Single clean Voice Level meter bar
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Voice Level")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Spacer()

                        Text(voiceLevelHint)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                            .lineLimit(1)

                        if isRecordingActive {
                            Text(String(format: "%.1f s", capture.recordingDuration))
                                .font(.system(size: 12.5, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(DoodleTheme.Colors.coral)
                                .padding(.leading, 6)
                        }
                    }

                    GeometryReader { proxy in
                        let normalized = normalizedVoiceLevel
                        let width = max(0, normalized * proxy.size.width)

                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(DoodleTheme.Colors.paperBright)

                            Capsule()
                                .fill(voiceLevelBarColor)
                                .frame(width: width)
                        }
                        .overlay(
                            Capsule()
                                .stroke(DoodleTheme.Colors.ink.opacity(0.85), lineWidth: DoodleTheme.Stroke.thin)
                        )
                    }
                    .frame(height: 16)
                    .animation(.easeOut(duration: 0.08), value: normalizedVoiceLevel)
                }
                .padding(14)
                .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(DoodleTheme.Colors.ink.opacity(0.78), lineWidth: DoodleTheme.Stroke.thin)
                )

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        micTestPrimaryButton
                        micTestSecondaryControls
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        micTestPrimaryButton
                        micTestSecondaryControls
                    }
                }

                if let lastErrorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(DoodleTheme.Colors.coral)
                        Text(lastErrorMessage)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DoodleTheme.Colors.surfaceCoral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink.opacity(0.82), lineWidth: DoodleTheme.Stroke.thin)
                    )
                }

                if let summary = lastTestSummary {
                    testResultSection(summary: summary, result: lastTranscription)
                }
            }
        }
    }

    private var micTestPrimaryButton: some View {
        DoodleActionButton(
            title: isRecordingActive ? "Stop & Transcribe" : "Test Mic & Transcribe",
            symbol: isRecordingActive ? "stop.circle.fill" : "mic.fill",
            accent: isRecordingActive ? DoodleTheme.Colors.coral : DoodleTheme.Colors.yellow,
            height: 50,
            fillsWidth: false
        ) {
            if isRecordingActive {
                stopAndTranscribe()
            } else {
                startRecording()
            }
        }
        .frame(minWidth: 230)
        .disabled(!permissions.isMicrophoneAuthorized || isStartingOrStopping)
        .opacity((!permissions.isMicrophoneAuthorized || isStartingOrStopping) ? 0.55 : 1.0)
    }

    @ViewBuilder
    private var micTestSecondaryControls: some View {
        if isRecordingActive {
            DoodleCompactButton(
                title: "Cancel",
                symbol: "xmark",
                accent: DoodleTheme.Colors.paperBright,
                height: 40
            ) {
                capture.cancelRecording()
                lastErrorMessage = nil
            }
        }

        if !permissions.isMicrophoneAuthorized {
            HStack(spacing: 8) {
                Text("Microphone access is needed to test.")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.coral)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                DoodleCompactButton(
                    title: "Allow Mic",
                    accent: DoodleTheme.Colors.yellow,
                    height: 30
                ) {
                    Task { _ = await permissions.requestMicrophonePermission() }
                }
            }
        }
    }

    private func testResultSection(summary: MicTestSummary, result: TranscriptionResult?) -> some View {
        let hasClearSpeech = (result?.speechDetected == true) && !(result?.text.isEmpty ?? true)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: hasClearSpeech ? "checkmark.circle.fill" : "waveform")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(hasClearSpeech ? DoodleTheme.Colors.mint : DoodleTheme.Colors.orange)

                Text(summary.headline(hasSpeech: hasClearSpeech))
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                if let result, !result.text.isEmpty {
                    DoodleCompactButton(
                        title: copiedTranscriptFeedback ? "Copied!" : "Copy",
                        symbol: copiedTranscriptFeedback ? "checkmark" : "doc.on.doc",
                        accent: copiedTranscriptFeedback ? DoodleTheme.Colors.mint : DoodleTheme.Colors.surfaceBlue,
                        height: 30
                    ) {
                        if appState.copyTextToClipboard(result.text) {
                            copiedTranscriptFeedback = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedTranscriptFeedback = false
                            }
                        }
                    }
                }
            }

            if let result {
                Text(result.text.isEmpty ? "No words were detected. Try speaking closer to your microphone." : result.text)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(result.text.isEmpty ? DoodleTheme.Colors.ink.opacity(0.66) : DoodleTheme.Colors.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(13)
                    .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink.opacity(0.75), lineWidth: DoodleTheme.Stroke.thin)
                    )
            }
        }
        .padding(14)
        .background(
            hasClearSpeech ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.surfaceButter,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(DoodleTheme.Colors.ink.opacity(0.80), lineWidth: DoodleTheme.Stroke.thin)
        )
    }

    // MARK: - Simple Voice Model Card (Zero Jargon)

    private var voiceModelCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.mint)

                    Text("Voice Model")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Spacer()

                    StatusPill(
                        label: voiceModelStatusLabel,
                        color: voiceModelStatusColor,
                        isPulsing: isModelBusy
                    )
                }

                Text("Hush turns your speech into text privately right on your Mac — no internet connection required.")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)

                if case let .downloading(progress, _) = modelManager.state {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Downloading voice model…")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                            Spacer()
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(DoodleTheme.Colors.coral)
                        }
                        ProgressView(value: progress, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(DoodleTheme.Colors.coral)
                    }
                    .padding(12)
                    .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink.opacity(0.78), lineWidth: DoodleTheme.Stroke.thin)
                    )
                } else if case .verifying = modelManager.state {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Checking voice model files…")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink.opacity(0.78), lineWidth: DoodleTheme.Stroke.thin)
                    )
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        voiceModelActionButtons
                        Spacer()
                        voiceModelRemoveButton
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            voiceModelActionButtons
                        }
                        voiceModelRemoveButton
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var voiceModelActionButtons: some View {
        if isDownloadingModels {
            DoodleCompactButton(
                title: "Cancel Download",
                symbol: "xmark",
                accent: DoodleTheme.Colors.surfaceCoral,
                height: 34
            ) {
                modelManager.cancelDownload()
            }
        } else if !isModelsReadyOnDisk {
            DoodleCompactButton(
                title: "Download",
                symbol: "arrow.down.circle.fill",
                accent: DoodleTheme.Colors.yellow,
                height: 34
            ) {
                lastErrorMessage = nil
                Task {
                    do {
                        try await modelManager.ensureModelsAvailable()
                        await appState.loadSpeechModelsIfReady()
                    } catch is CancellationError {
                        // Cancelled intentionally.
                    } catch {
                        lastErrorMessage = "Could not download the voice model. Please check your connection and try again."
                    }
                }
            }
        }

        DoodleCompactButton(
            title: "Verify",
            symbol: "checkmark.shield",
            accent: DoodleTheme.Colors.paperBright,
            height: 34
        ) {
            lastErrorMessage = nil
            _ = modelManager.checkLocalAvailability()
        }
        .disabled(isDownloadingModels)
        .opacity(isDownloadingModels ? 0.50 : 1.0)

        DoodleCompactButton(
            title: isEngineReady ? "Reload" : "Load",
            symbol: "arrow.clockwise",
            accent: DoodleTheme.Colors.surfaceSage,
            height: 34
        ) {
            lastErrorMessage = nil
            Task {
                do {
                    if isEngineReady {
                        await appState.unloadSpeechModels()
                    }
                    try await appState.loadSpeechModels()
                } catch {
                    lastErrorMessage = "Could not load the voice model. Try verifying or downloading it again."
                }
            }
        }
        .disabled(!isModelsReadyOnDisk || isEngineLoadingOrTranscribing)
        .opacity((!isModelsReadyOnDisk || isEngineLoadingOrTranscribing) ? 0.50 : 1.0)
    }

    private var voiceModelRemoveButton: some View {
        DoodleCompactButton(
            title: "Remove",
            symbol: "trash",
            accent: DoodleTheme.Colors.surfaceCoral,
            height: 34
        ) {
            lastErrorMessage = nil
            Task {
                await appState.unloadSpeechModels()
                do {
                    try modelManager.deleteModels()
                } catch {
                    lastErrorMessage = "Could not remove the voice model files."
                }
            }
        }
        .disabled(!isModelsReadyOnDisk && !isDownloadingModels)
        .opacity((!isModelsReadyOnDisk && !isDownloadingModels) ? 0.45 : 1.0)
    }

    // MARK: - Actions

    private func startRecording() {
        lastErrorMessage = nil
        lastTestSummary = nil
        lastTranscription = nil
        copiedTranscriptFeedback = false

        guard permissions.isMicrophoneAuthorized else {
            lastErrorMessage = "Microphone access is required. Click Allow Mic above or open System Settings."
            return
        }

        isStartingOrStopping = true
        Task {
            defer { isStartingOrStopping = false }
            do {
                try await capture.startRecordingAsync()
            } catch {
                lastErrorMessage = friendlyCaptureErrorMessage(error)
            }
        }
    }

    private func stopAndTranscribe() {
        lastErrorMessage = nil
        lastTranscription = nil
        copiedTranscriptFeedback = false
        isStartingOrStopping = true

        Task {
            defer { isStartingOrStopping = false }

            let finalized: FinalizedAudio
            do {
                finalized = try await capture.stopRecordingAsync()
            } catch {
                lastErrorMessage = friendlyCaptureErrorMessage(error)
                return
            }

            let summary = MicTestSummary(duration: finalized.duration)
            lastTestSummary = summary

            if !isEngineReady {
                await appState.loadSpeechModelsIfReady()
            }

            guard isEngineReady else {
                lastErrorMessage = String(
                    format: "Heard %.1f seconds of audio, but the voice model isn't ready yet. Click Download or Load below.",
                    finalized.duration
                )
                return
            }

            let request = TranscriptionRequest(
                samples: finalized.samples,
                sampleRate: finalized.sampleRate
            )

            do {
                let result = try await appState.transcribe(request)
                lastTranscription = result
            } catch {
                lastErrorMessage = "Could not turn your test recording into text. Try recording a bit longer."
            }
        }
    }

    private func friendlyCaptureErrorMessage(_ error: Error) -> String {
        if let captureError = error as? AudioCaptureError {
            switch captureError {
            case .permissionDenied:
                return "Microphone access isn't enabled. Allow access to test your microphone."
            case .microphoneUnavailable:
                return "No microphone was found. Connect a microphone or pick one from the list above."
            case .tooShort:
                return "Recording was too brief. Hold for at least half a second while speaking."
            case .emptyOrSilent:
                return "No sound was heard from this microphone. Check your input device or speak a little louder."
            case .alreadyRecording:
                return "A microphone test is already running."
            case .formatMismatch, .conversionFailed, .interrupted:
                return "The microphone connection was interrupted. Please try again."
            }
        }
        return "Could not complete the microphone test. Please try again."
    }

    // MARK: - Derived Labels & Level Helpers

    private var normalizedVoiceLevel: Double {
        let rmsBoosted = Double(capture.currentRMS) * 6.5
        let peakWeighted = Double(capture.currentPeak) * 0.70
        let raw = max(rmsBoosted, peakWeighted)
        guard raw.isFinite else { return 0 }
        return min(max(raw, 0), 1)
    }

    private var voiceLevelBarColor: Color {
        if normalizedVoiceLevel > 0.72 {
            return DoodleTheme.Colors.coral
        } else if normalizedVoiceLevel > 0.12 {
            return DoodleTheme.Colors.mint
        }
        return DoodleTheme.Colors.yellow
    }

    private var voiceLevelHint: String {
        guard isRecordingActive else {
            return "Press Test Mic to check your input"
        }
        if normalizedVoiceLevel > 0.15 {
            return "Hearing your voice clearly"
        }
        return "Listening — speak normally"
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

    private var isModelBusy: Bool {
        switch modelManager.state {
        case .checking, .downloading, .verifying:
            return true
        case .idle, .ready, .failed:
            break
        }
        if case .loading = appState.speechEngineState { return true }
        return false
    }

    private var voiceModelStatusLabel: String {
        switch modelManager.state {
        case .idle:
            return "Not Downloaded"
        case .checking:
            return "Checking…"
        case let .downloading(progress, _):
            return "Downloading \(Int((progress * 100).rounded()))%"
        case .verifying:
            return "Checking Files…"
        case .failed:
            return "Needs Attention"
        case .ready:
            switch appState.speechEngineState {
            case .ready:
                return "Ready"
            case .loading:
                return "Preparing…"
            case .transcribing:
                return "Listening…"
            case .unloaded:
                return "Downloaded"
            case .failed:
                return "Needs Reload"
            }
        }
    }

    private var voiceModelStatusColor: Color {
        switch modelManager.state {
        case .idle:
            return DoodleTheme.Colors.orange
        case .checking, .downloading, .verifying:
            return DoodleTheme.Colors.yellow
        case .failed:
            return DoodleTheme.Colors.coral
        case .ready:
            switch appState.speechEngineState {
            case .ready:
                return DoodleTheme.Colors.mint
            case .loading, .transcribing:
                return DoodleTheme.Colors.yellow
            case .unloaded:
                return DoodleTheme.Colors.blue
            case .failed:
                return DoodleTheme.Colors.coral
            }
        }
    }

    private var isEngineReady: Bool {
        if case .ready = appState.speechEngineState { return true }
        return false
    }

    private var isEngineLoadingOrTranscribing: Bool {
        switch appState.speechEngineState {
        case .loading, .transcribing:
            return true
        case .unloaded, .ready, .failed:
            return false
        }
    }

    private var captureStateLabel: String {
        switch capture.state {
        case .idle, .cancelled:
            return "Ready"
        case .arming:
            return "Starting…"
        case .recording:
            return "Listening"
        case .finalizing:
            return "Finishing…"
        case .failed:
            return "Needs Retry"
        }
    }

    private var captureStateColor: Color {
        switch capture.state {
        case .idle, .cancelled:
            return DoodleTheme.Colors.mint
        case .arming, .finalizing:
            return DoodleTheme.Colors.yellow
        case .recording:
            return DoodleTheme.Colors.coral
        case .failed:
            return DoodleTheme.Colors.coral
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
}

// MARK: - Shared Microphone Selector Row

struct MicrophoneSelectorRow: View {
    @Bindable var appState: AppState

    private var devices: [AudioInputDevice] {
        appState.audioCaptureService.availableInputDevices
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "mic.fill")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(DoodleTheme.Colors.coral)
                .frame(width: 32, height: 32)
                .background(DoodleTheme.Colors.paperBright, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(DoodleTheme.Colors.ink.opacity(0.80), lineWidth: DoodleTheme.Stroke.thin)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("Microphone")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .lineLimit(1)

                Text(selectedSubtitle)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Spacer(minLength: 8)

            Picker("Microphone", selection: $appState.selectedInputDeviceUID) {
                Text("Automatic")
                    .tag(String?.none)

                ForEach(devices) { device in
                    Text(deviceLabel(device))
                        .tag(Optional(device.uid))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 230)

            DoodleCompactButton(
                title: "Refresh",
                symbol: "arrow.clockwise",
                accent: DoodleTheme.Colors.paperBright,
                height: 30
            ) {
                appState.audioCaptureService.refreshInputDevices()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DoodleTheme.Colors.ink.opacity(0.78), lineWidth: DoodleTheme.Stroke.thin)
        )
        .onAppear {
            appState.audioCaptureService.refreshInputDevices()
        }
    }

    private var selectedSubtitle: String {
        if let uid = appState.selectedInputDeviceUID,
           let match = devices.first(where: { $0.uid == uid }) {
            return "Always use \(match.name)"
        }
        let activeName = appState.audioCaptureService.inputDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !activeName.isEmpty {
            return "Automatic · Using \(activeName)"
        }
        return "Automatic · Switches safely if silent"
    }

    private func deviceLabel(_ device: AudioInputDevice) -> String {
        if device.isBuiltIn {
            return "\(device.name) (Built-in)"
        }
        if device.isDefault {
            return "\(device.name) (Default)"
        }
        return device.name
    }
}

private struct MicTestSummary: Equatable {
    let duration: TimeInterval

    func headline(hasSpeech: Bool) -> String {
        let formatted = String(format: "%.1f", duration)
        if hasSpeech {
            return "Heard \(formatted) seconds of clear speech"
        }
        return "Heard \(formatted) seconds of audio"
    }
}

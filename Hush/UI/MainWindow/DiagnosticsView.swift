import SwiftUI

/// Plain-English microphone tester, audio routing preferences, and local voice model manager.
struct DiagnosticsView: View {
    @Bindable var appState: AppState

    @State private var lastTestSummary: MicTestSummary?
    @State private var lastTranscription: TranscriptionResult?
    @State private var lastErrorMessage: String?
    @State private var copiedTranscriptFeedback = false
    @State private var isStartingOrStopping = false
    @State private var modelPendingDeletion: ASRModelChoice?

    private var permissions: PermissionsService { appState.permissionsService }
    private var capture: AudioCaptureService { appState.audioCaptureService }
    private var modelManager: ModelManager { appState.modelManager }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                micTesterCard
                voiceModelsCard
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 26)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Audio & Models")
        .task {
            permissions.refreshAllStatuses()
            capture.refreshInputDevices()
            modelManager.refreshInstalledModels()
            _ = modelManager.checkLocalAvailability()
            await appState.loadSpeechModelsIfReady()
        }
        .confirmationDialog(
            "Delete \(modelPendingDeletion?.displayName ?? "model")?",
            isPresented: Binding(
                get: { modelPendingDeletion != nil },
                set: { if !$0 { modelPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let model = modelPendingDeletion {
                Button("Delete (\(model.formattedSize))", role: .destructive) {
                    appState.deleteModel(model.id)
                    modelPendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) {
                modelPendingDeletion = nil
            }
        } message: {
            if let model = modelPendingDeletion {
                Text("This removes \(model.displayName) (\(model.formattedSize)) from this Mac. You can download it again anytime.")
            }
        }
    }

    // MARK: - Microphone & Test Card

    private var micTesterCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.and.mic")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)

                    Text("Microphone & Test")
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

                // Sole microphone selector in the entire app
                MicrophoneSelectorRow(appState: appState)

                DoodleRowDivider()

                // Live Voice Level meter bar
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("Voice Level")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Spacer()

                        Text(voiceLevelHint)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.62))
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
                                .fill(DoodleTheme.Colors.ink.opacity(0.08))

                            Capsule()
                                .fill(voiceLevelBarColor)
                                .frame(width: width)
                        }
                    }
                    .frame(height: 12)
                    .animation(.easeOut(duration: 0.08), value: normalizedVoiceLevel)
                }
                .padding(.vertical, 4)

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
                    .background(DoodleTheme.Colors.surfaceCoral, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }

                if let summary = lastTestSummary {
                    testResultSection(summary: summary, result: lastTranscription)
                }

                DoodleRowDivider()

                DoodleToggleRow(
                    title: "Auto-Pause Media",
                    subtitle: "Pauses music or videos while you dictate and resumes when you finish. Tip: you can keep listening on AirPods while choosing your Mac's built-in mic above.",
                    isOn: $appState.autoPauseMedia,
                    accent: HushTheme.brandAccent
                )
            }
        }
    }

    private var micTestPrimaryButton: some View {
        DoodleActionButton(
            title: isRecordingActive ? "Stop & Transcribe" : "Test Mic & Transcribe",
            symbol: isRecordingActive ? "stop.circle.fill" : "mic.fill",
            accent: isRecordingActive ? DoodleTheme.Colors.coral : DoodleTheme.Colors.yellow,
            height: 48,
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
                accent: DoodleTheme.Colors.paperWarm,
                height: 36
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
                    .foregroundStyle(hasClearSpeech ? HushTheme.brandAccent : DoodleTheme.Colors.orange)

                Text(summary.headline(hasSpeech: hasClearSpeech))
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                if let result, !result.text.isEmpty {
                    DoodleCompactButton(
                        title: copiedTranscriptFeedback ? "Copied!" : "Copy",
                        symbol: copiedTranscriptFeedback ? "checkmark" : "doc.on.doc",
                        accent: copiedTranscriptFeedback ? DoodleTheme.Colors.mint.opacity(0.45) : DoodleTheme.Colors.paperBright,
                        height: 28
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
                    .padding(12)
                    .background(DoodleTheme.Colors.paperBright.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .background(
            hasClearSpeech ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.surfaceButter,
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
    }

    // MARK: - Voice Models Card (Multi-Model Catalog)

    private var voiceModelsCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(HushTheme.brandAccent)

                    Text("Voice Models")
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

                Text("Hush turns your speech into text privately on your Mac — no internet connection needed once a model is downloaded.")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)

                if let error = appState.modelActionError {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(DoodleTheme.Colors.coral)
                        Text(error)
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        DoodleCompactButton(
                            title: "Dismiss",
                            accent: DoodleTheme.Colors.paperBright,
                            height: 26
                        ) {
                            appState.modelActionError = nil
                        }
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DoodleTheme.Colors.surfaceCoral, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }

                VStack(spacing: 0) {
                    ForEach(Array(appState.availableModels.enumerated()), id: \.element.id) { index, model in
                        if index > 0 {
                            DoodleRowDivider()
                        }
                        modelRow(model)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func modelRow(_ model: ASRModelChoice) -> some View {
        let isActive = appState.selectedModelID == model.id
        let isInstalled = appState.installedModelIDs.contains(model.id)
        let isRecommended = appState.isRecommendedModel(model)
        let isDownloadingThis = appState.downloadingModelID == model.id
        let isAnotherDownloading = appState.downloadingModelID != nil && !isDownloadingThis
        let downloadProgress = appState.modelDownloadProgress[model.id] ?? 0
        let isSupported = model.isSupportedOnCurrentMac

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(model.displayName)
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(isSupported ? DoodleTheme.Colors.ink : DoodleTheme.Colors.ink.opacity(0.5))
                            .lineLimit(1)

                        if isActive {
                            modelBadge("Active", tint: DoodleTheme.Colors.mint.opacity(0.28))
                        }

                        if isRecommended {
                            modelBadge("Recommended", tint: DoodleTheme.Colors.yellow.opacity(0.32))
                        }

                        if isInstalled && !isActive {
                            modelBadge("Installed", tint: DoodleTheme.Colors.blue.opacity(0.22))
                        }
                    }

                    Text("\(model.formattedSize) · \(model.languagesSummary)")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.58))

                    Text(model.shortDescription)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(isSupported ? 0.68 : 0.45))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 10)

                modelRowTrailingAction(
                    model: model,
                    isActive: isActive,
                    isInstalled: isInstalled,
                    isDownloadingThis: isDownloadingThis,
                    isAnotherDownloading: isAnotherDownloading,
                    isSupported: isSupported
                )
            }

            if isDownloadingThis {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Downloading \(model.displayName)…")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.75))
                        Spacer()
                        Text("\(Int((downloadProgress * 100).rounded()))%")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DoodleTheme.Colors.ink)
                    }
                    ProgressView(value: downloadProgress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(HushTheme.brandAccent)
                }
            }
        }
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func modelRowTrailingAction(
        model: ASRModelChoice,
        isActive: Bool,
        isInstalled: Bool,
        isDownloadingThis: Bool,
        isAnotherDownloading: Bool,
        isSupported: Bool
    ) -> some View {
        if !isSupported {
            Text("Requires macOS \(model.minimumMacOSMajorVersion)+")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.45))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(DoodleTheme.Colors.ink.opacity(0.06), in: Capsule())
        } else if isDownloadingThis {
            DoodleCompactButton(
                title: "Cancel",
                symbol: "xmark",
                accent: DoodleTheme.Colors.surfaceCoral,
                height: 30
            ) {
                modelManager.cancelDownload()
            }
        } else if isInstalled {
            if isActive {
                if isEngineReady {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(HushTheme.brandAccent)
                        Text("In Use")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                    }
                    .padding(.horizontal, 8)
                } else {
                    Button {
                        Task {
                            await appState.selectAndLoadModel(model.id)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if appState.isSwitchingModel {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(appState.isSwitchingModel ? "Loading…" : "Load")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(DoodleTheme.Colors.surfaceSage, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(DoodleTheme.Colors.ink.opacity(0.18), lineWidth: DoodleTheme.Stroke.hairline)
                        )
                    }
                    .buttonStyle(DoodlePressStyle())
                    .disabled(appState.isSwitchingModel || appState.dictationCoordinator.isBusy)
                }
            } else {
                HStack(spacing: 6) {
                    Button {
                        Task {
                            await appState.selectAndLoadModel(model.id)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if appState.isSwitchingModel {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text("Use")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(DoodleTheme.Colors.yellow, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(DoodleTheme.Colors.ink.opacity(0.22), lineWidth: DoodleTheme.Stroke.hairline)
                        )
                    }
                    .buttonStyle(DoodlePressStyle())
                    .disabled(appState.isSwitchingModel || appState.dictationCoordinator.isBusy)

                    Button {
                        modelPendingDeletion = model
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                            .frame(width: 30, height: 30)
                            .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(DoodlePressStyle())
                    .disabled(appState.isSwitchingModel)
                    .help("Remove \(model.displayName) from this Mac")
                    .accessibilityLabel("Remove \(model.displayName)")
                }
            }
        } else {
            DoodleCompactButton(
                title: "Download",
                symbol: "arrow.down.circle",
                accent: isActive ? DoodleTheme.Colors.yellow : DoodleTheme.Colors.paperWarm,
                height: 30
            ) {
                Task {
                    await appState.installModel(model.id)
                }
            }
            .disabled(isAnotherDownloading)
            .opacity(isAnotherDownloading ? 0.5 : 1.0)
        }
    }

    private func modelBadge(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .bold, design: .rounded))
            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.84))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint, in: Capsule())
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
            return HushTheme.brandAccent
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

    private var isModelBusy: Bool {
        if appState.downloadingModelID != nil || appState.isSwitchingModel {
            return true
        }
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
        if appState.isSwitchingModel {
            return "Switching…"
        }
        if appState.downloadingModelID != nil {
            return "Downloading…"
        }
        switch modelManager.state {
        case .idle:
            return appState.installedModelIDs.isEmpty ? "None Downloaded" : "Choose a Model"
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
        if appState.isSwitchingModel || appState.downloadingModelID != nil {
            return DoodleTheme.Colors.yellow
        }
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

// MARK: - Microphone Selector Row (Used Exclusively in Audio & Models)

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
                .frame(width: 34, height: 34)
                .background(DoodleTheme.Colors.surfaceCoral, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("Microphone")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .lineLimit(1)

                Text(selectedSubtitle)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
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
            .frame(maxWidth: 240)

            DoodleCompactButton(
                title: "Refresh",
                symbol: "arrow.clockwise",
                accent: DoodleTheme.Colors.paperWarm,
                height: 30
            ) {
                appState.audioCaptureService.refreshInputDevices()
            }
        }
        .padding(.vertical, 4)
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
        if device.isBuiltIn && device.isDefault {
            return "\(device.name) (Built-in, Default)"
        }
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

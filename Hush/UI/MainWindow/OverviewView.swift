import AppKit
import SwiftUI

struct OverviewView: View {
    @Bindable var appState: AppState

    @State private var scratchpadText = ""
    @State private var copiedScratchpadFeedback = false
    @State private var copiedLastFeedback = false
    @State private var isDropStripHovering = false
    @FocusState private var isScratchpadFocused: Bool

    private var permissions: PermissionsService { appState.permissionsService }

    private var needsSetupBanner: Bool {
        !permissions.isMicrophoneAuthorized || !permissions.isAccessibilityTrusted
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if needsSetupBanner {
                    compactSetupNeededBanner
                }

                welcomeHeroCard
                audioDropStrip
                scratchpadCard
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 26)
            .frame(maxWidth: 920)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Home")
        .onAppear {
            appState.permissionsService.refreshAllStatuses()
            appState.refreshWeeklyStats()
        }
    }

    // MARK: - Compact Setup Needed Banner (Only When Mic or Accessibility Missing)

    private var compactSetupNeededBanner: some View {
        DoodlePanel(background: DoodleTheme.Colors.surfaceButter, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Setup Needed")
                            .font(.system(size: 15.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Text("Allow Microphone and Accessibility access so Hush can hear you and type at your cursor.")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.75))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    DoodleCompactButton(
                        title: "Refresh",
                        symbol: "arrow.clockwise",
                        accent: DoodleTheme.Colors.paperBright,
                        height: 30
                    ) {
                        appState.refreshPermissionsAndHotkey()
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        setupNeededChips
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        setupNeededChips
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var setupNeededChips: some View {
        if !permissions.isMicrophoneAuthorized {
            setupChip(
                icon: "mic.fill",
                title: "Microphone",
                status: permissions.microphoneStatusLabel,
                actionTitle: "Allow",
                onGrant: {
                    Task { _ = await permissions.requestMicrophonePermission() }
                },
                onOpenSettings: {
                    permissions.openMicrophoneSystemSettings()
                }
            )
        }

        if !permissions.isAccessibilityTrusted {
            setupChip(
                icon: "accessibility",
                title: "Accessibility",
                status: "Needed",
                actionTitle: "Allow",
                onGrant: {
                    _ = permissions.requestAccessibilityAccess()
                    appState.refreshPermissionsAndHotkey()
                },
                onOpenSettings: {
                    permissions.openAccessibilitySettings()
                }
            )
        }
    }

    private func setupChip(
        icon: String,
        title: String,
        status: String,
        actionTitle: String,
        onGrant: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(DoodleTheme.Colors.ink)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .lineLimit(1)
                Text(status)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            DoodleCompactButton(
                title: actionTitle,
                accent: DoodleTheme.Colors.yellow,
                height: 28,
                action: onGrant
            )

            DoodleCompactButton(
                title: "Settings",
                accent: DoodleTheme.Colors.paperBright,
                height: 28,
                action: onOpenSettings
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DoodleTheme.Colors.paperBright.opacity(0.88), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
        )
    }

    // MARK: - Centered Welcome Hero Card

    private var welcomeHeroCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 28) {
            VStack(spacing: 16) {
                // Clean Hush brand mark with waves intact (no concentric background circles)
                HushBrandMark(size: 86)
                    .shadow(color: DoodleTheme.Colors.ink.opacity(0.06), radius: 8, x: 0, y: 3)

                VStack(spacing: 6) {
                    Text(heroHeadline)
                        .font(.system(size: 30, weight: .black, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)

                    Text("Speak naturally anywhere on your Mac — your words appear right where your cursor is.")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                        .fixedSize(horizontal: false, vertical: true)
                }

                DoodleActionButton(
                    title: primaryActionLabel,
                    symbol: primaryActionIcon,
                    accent: primaryActionAccent,
                    height: 56,
                    fillsWidth: false
                ) {
                    appState.toggleDictation()
                }
                .frame(minWidth: 230)
                .disabled(isProcessingOrInserting)
                .opacity(isProcessingOrInserting ? 0.70 : 1.0)

                // Unobtrusive weekly stats pill
                weeklyStatsPill

                // Clearly separated shortcut hint chips & active mic indicator
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        startFinishShortcutChip
                        cancelCopyShortcutChip
                        activeMicrophoneChip
                    }

                    VStack(spacing: 8) {
                        HStack(spacing: 10) {
                            startFinishShortcutChip
                            cancelCopyShortcutChip
                        }
                        activeMicrophoneChip
                    }
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var weeklyStatsPill: some View {
        let stats = appState.weeklyStats
        let words = stats.wordsDictated
        let label: String
        if words == 0 {
            label = "0 words this week"
        } else {
            let wordUnit = words == 1 ? "word" : "words"
            let savedSeconds = stats.estimatedMinutesSaved * 60.0
            let savedText: String
            if savedSeconds < 60.0 {
                savedText = "< 1 min"
            } else {
                let mins = Int(stats.estimatedMinutesSaved.rounded())
                savedText = "~\(mins) min"
            }
            label = "\(words.formatted()) \(wordUnit) · \(savedText) saved this week"
        }

        return HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(HushTheme.brandAccent)

            Text(label)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(DoodleTheme.Colors.paperWarm.opacity(0.72), in: Capsule())
        .overlay(
            Capsule()
                .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
        )
    }

    private var startFinishShortcutChip: some View {
        HStack(spacing: 7) {
            Text("Start / Finish:")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                .lineLimit(1)
            ShortcutPartsKeycapsView(
                parts: appState.primaryHotkeyBinding.displayParts,
                fontSize: 11.5,
                height: 24
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(DoodleTheme.Colors.paperWarm.opacity(0.65), in: Capsule())
        .overlay(
            Capsule()
                .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
        )
    }

    private var cancelCopyShortcutChip: some View {
        HStack(spacing: 7) {
            Text("Cancel & Copy:")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                .lineLimit(1)
            KeycapView(symbol: "Esc", fontSize: 11.5, horizontalPadding: 9, height: 24)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(DoodleTheme.Colors.paperWarm.opacity(0.65), in: Capsule())
        .overlay(
            Capsule()
                .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
        )
    }

    private var activeMicrophoneChip: some View {
        let deviceName = appState.audioCaptureService.inputDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = deviceName.isEmpty ? "Automatic Mic" : deviceName

        return HStack(spacing: 5) {
            Image(systemName: "mic.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(DoodleTheme.Colors.coral)
            Text(displayName)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.78))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(DoodleTheme.Colors.paperWarm.opacity(0.65), in: Capsule())
        .overlay(
            Capsule()
                .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
        )
    }

    // MARK: - Audio File Drop Strip (Click or Drag-and-Drop)

    private var audioDropStrip: some View {
        Button {
            presentAudioFilePicker()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(HushTheme.brandAccent)
                    .frame(width: 34, height: 34)
                    .background(DoodleTheme.Colors.surfaceSage, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Drop an audio file to transcribe")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Text("M4A, WAV, MP3, AIFF, CAF, FLAC, AAC, or OGG — click to browse or drop anywhere in Hush.")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Text("Browse…")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (appState.isAudioDropTargeted || isDropStripHovering)
                    ? DoodleTheme.Colors.surfaceSage.opacity(0.75)
                    : DoodleTheme.Colors.paperBright.opacity(0.75),
                in: RoundedRectangle(cornerRadius: DoodleTheme.Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DoodleTheme.Radius.card, style: .continuous)
                    .stroke(
                        (appState.isAudioDropTargeted || isDropStripHovering)
                            ? HushTheme.brandAccent
                            : DoodleTheme.Colors.ink.opacity(0.22),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: DoodleTheme.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isDropStripHovering = hovering
        }
        .animation(.easeOut(duration: 0.14), value: isDropStripHovering)
    }

    private func presentAudioFilePicker() {
        let panel = NSOpenPanel()
        panel.title = "Choose an Audio File"
        panel.prompt = "Transcribe"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = AudioFileTranscriber.supportedContentTypes
        if panel.runModal() == .OK, let url = panel.url {
            appState.transcribeAudioFile(at: url)
        }
    }

    // MARK: - Compact Live Try-It Scratchpad

    private var scratchpadCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "pencil.and.outline")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)

                    Text("Try It Here")
                        .font(.system(size: 16.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    DoodleCompactButton(
                        title: copiedScratchpadFeedback ? "Copied!" : "Copy",
                        symbol: copiedScratchpadFeedback ? "checkmark" : "doc.on.doc",
                        accent: copiedScratchpadFeedback ? DoodleTheme.Colors.mint.opacity(0.45) : DoodleTheme.Colors.paperWarm,
                        height: 30
                    ) {
                        if appState.copyTextToClipboard(scratchpadText) {
                            copiedScratchpadFeedback = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedScratchpadFeedback = false
                            }
                        }
                    }
                    .disabled(scratchpadText.isEmpty)
                    .opacity(scratchpadText.isEmpty ? 0.45 : 1.0)

                    DoodleCompactButton(
                        title: "Clear",
                        symbol: "xmark",
                        accent: DoodleTheme.Colors.surfaceCoral,
                        height: 30
                    ) {
                        scratchpadText = ""
                    }
                    .disabled(scratchpadText.isEmpty)
                    .opacity(scratchpadText.isEmpty ? 0.45 : 1.0)
                }

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $scratchpadText)
                        .font(.system(size: 14.5, weight: .regular, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .scrollContentBackground(.hidden)
                        .focused($isScratchpadFocused)
                        .padding(12)
                        .frame(minHeight: 104, maxHeight: 170)

                    if scratchpadText.isEmpty {
                        Text(
                            appState.isLiveTypingEnabled
                                ? "Click here and press \(appState.primaryHotkeyBinding.displayString) to watch your words appear live…"
                                : "Click here and press \(appState.primaryHotkeyBinding.displayString) to dictate your words…"
                        )
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.42))
                            .padding(.horizontal, 17)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: DoodleTheme.Radius.control, style: .continuous)
                        .fill(DoodleTheme.Colors.paperWarm.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DoodleTheme.Radius.control, style: .continuous)
                        .stroke(
                            isScratchpadFocused ? HushTheme.brandAccent : HushTheme.hairline,
                            lineWidth: isScratchpadFocused ? 1.75 : 1.0
                        )
                )
                .animation(.easeOut(duration: 0.14), value: isScratchpadFocused)

                if let record = appState.lastDictation {
                    lastDictationInlineBar(record)
                }
            }
        }
    }

    private func lastDictationInlineBar(_ record: LastDictationRecord) -> some View {
        let displayedText = record.finalText

        return HStack(spacing: 10) {
            Text(record.timestamp.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.52))
                .lineLimit(1)

            Text(displayedText)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .textSelection(.enabled)

            Spacer(minLength: 6)

            DoodleCompactButton(
                title: copiedLastFeedback ? "Copied!" : "Copy",
                symbol: copiedLastFeedback ? "checkmark" : "doc.on.doc",
                accent: copiedLastFeedback ? DoodleTheme.Colors.mint.opacity(0.45) : DoodleTheme.Colors.paperBright,
                height: 28
            ) {
                if appState.copyTextToClipboard(displayedText) {
                    copiedLastFeedback = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.4))
                        copiedLastFeedback = false
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DoodleTheme.Colors.paperWarm.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Derived State Helpers

    private var isProcessingOrInserting: Bool {
        switch appState.dictationCoordinator.state {
        case .processing, .inserting:
            return true
        case .idle, .arming, .listening, .notice:
            return false
        }
    }

    private var primaryActionAccent: Color {
        switch appState.dictationCoordinator.state {
        case .arming, .listening:
            return DoodleTheme.Colors.mint
        case .processing, .inserting:
            return DoodleTheme.Colors.orange
        case .idle, .notice:
            return DoodleTheme.Colors.yellow
        }
    }

    private var primaryActionLabel: String {
        switch appState.dictationCoordinator.state {
        case .arming:
            return "Starting…"
        case .listening:
            return "Finish Dictating"
        case .processing, .inserting:
            return "Finishing…"
        case .idle, .notice:
            return "Dictate Now"
        }
    }

    private var primaryActionIcon: String {
        switch appState.dictationCoordinator.state {
        case .arming, .listening:
            return "checkmark.circle.fill"
        case .processing, .inserting:
            return "ellipsis.circle.fill"
        case .idle, .notice:
            return "mic.fill"
        }
    }

    private var heroHeadline: String {
        if !permissions.isMicrophoneAuthorized || !permissions.isAccessibilityTrusted {
            return "Welcome to Hush"
        }

        switch appState.dictationCoordinator.state {
        case .arming:
            return "Starting Microphone…"
        case .listening:
            return "Listening…"
        case .processing, .inserting:
            return "Finishing Up…"
        case .idle, .notice:
            break
        }

        switch appState.speechEngineState {
        case .loading, .ready, .unloaded:
            return "Welcome to Hush"
        case .transcribing:
            return "Finishing Up…"
        case .failed:
            return "Check Voice Model"
        }
    }
}

// MARK: - Shared Refined Toggle Row, Permissions & Badges

struct DoodleToggleRow: View {
    let title: String
    let subtitle: String
    var badgeText: String? = nil
    var badgeColor: Color = DoodleTheme.Colors.mint
    @Binding var isOn: Bool
    var accent: Color = HushTheme.brandAccent
    var isDisabled: Bool = false

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    if let badgeText {
                        Text(badgeText)
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.82))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(badgeColor.opacity(0.22), in: Capsule())
                    }
                }

                Text(subtitle)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(accent)
                .controlSize(.regular)
                .disabled(isDisabled)
                .accessibilityLabel(title)
        }
        .padding(.vertical, 9)
        .opacity(isDisabled ? 0.56 : 1.0)
    }
}

struct PermissionsReadinessCard: View {
    @Bindable var appState: AppState

    private var permissions: PermissionsService { appState.permissionsService }

    var body: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(HushTheme.brandAccent)

                    Text("Permissions")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    HotkeyShortcutBadge(
                        binding: appState.primaryHotkeyBinding,
                        serviceState: appState.hotkeyService.state
                    )

                    Spacer()

                    DoodleCompactButton(
                        title: "Refresh",
                        symbol: "arrow.clockwise",
                        accent: DoodleTheme.Colors.paperWarm,
                        height: 30
                    ) {
                        appState.refreshPermissionsAndHotkey()
                    }
                }
                .padding(.bottom, 4)

                PermissionActionRow(
                    icon: "mic.fill",
                    title: "Microphone",
                    detail: "Lets Hush hear your voice while you dictate.",
                    statusLabel: permissions.microphoneStatusLabel,
                    statusColor: permissions.microphoneStatusColor,
                    isGranted: permissions.isMicrophoneAuthorized,
                    onGrant: {
                        Task {
                            _ = await permissions.requestMicrophonePermission()
                        }
                    },
                    onOpenSettings: {
                        permissions.openMicrophoneSystemSettings()
                    }
                )

                DoodleRowDivider()

                PermissionActionRow(
                    icon: "accessibility",
                    title: "Accessibility",
                    detail: "Lets \(appState.primaryHotkeyBinding.displayString) work in any app and type text at your cursor.",
                    statusLabel: permissions.isAccessibilityTrusted ? "Granted" : "Needed",
                    statusColor: permissions.isAccessibilityTrusted ? DoodleTheme.Colors.mint : DoodleTheme.Colors.orange,
                    isGranted: permissions.isAccessibilityTrusted,
                    onGrant: {
                        _ = permissions.requestAccessibilityAccess()
                        appState.refreshPermissionsAndHotkey()
                    },
                    onOpenSettings: {
                        permissions.openAccessibilitySettings()
                    }
                )

                DoodleRowDivider()

                PermissionActionRow(
                    icon: "keyboard",
                    title: "Input Monitoring",
                    detail: "Optional backup shortcut permission if macOS asks after an update.",
                    statusLabel: permissions.hasInputMonitoringAccess ? "Granted" : "Optional",
                    statusColor: permissions.hasInputMonitoringAccess ? DoodleTheme.Colors.mint : DoodleTheme.Colors.gray,
                    isGranted: permissions.hasInputMonitoringAccess,
                    onGrant: {
                        _ = permissions.requestInputMonitoringAccess()
                        appState.refreshPermissionsAndHotkey()
                    },
                    onOpenSettings: {
                        permissions.openInputMonitoringSettings()
                    }
                )

                if !permissions.isAccessibilityTrusted {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                        Text("If macOS still shows Accessibility as needed after turning it on, relaunch Hush.")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        DoodleCompactButton(
                            title: "Relaunch Hush",
                            accent: DoodleTheme.Colors.yellow,
                            height: 30
                        ) {
                            permissions.relaunchApplication()
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(DoodleTheme.Colors.surfaceButter, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .padding(.top, 6)
                }
            }
        }
    }
}

struct PermissionActionRow: View {
    var icon: String = "shield"
    let title: String
    let detail: String
    let statusLabel: String
    let statusColor: Color
    let isGranted: Bool
    let onGrant: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .frame(width: 34, height: 34)
                .background(
                    isGranted ? DoodleTheme.Colors.surfaceSage : statusColor.opacity(0.22),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            StatusPill(label: statusLabel, color: statusColor)

            if !isGranted {
                DoodleCompactButton(
                    title: "Allow",
                    accent: DoodleTheme.Colors.yellow,
                    height: 30,
                    action: onGrant
                )
            }

            DoodleCompactButton(
                title: "Settings",
                accent: DoodleTheme.Colors.paperWarm,
                height: 30,
                action: onOpenSettings
            )
        }
        .padding(.vertical, 8)
    }
}

struct HotkeyShortcutBadge: View {
    let binding: HotkeyBinding
    let serviceState: HotkeyServiceState

    var body: some View {
        HStack(spacing: 6) {
            Text(binding.displayString)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            StatusPill(label: tapStatusLabel, color: tapStatusColor)
        }
    }

    private var tapStatusLabel: String {
        switch serviceState {
        case .stopped:
            return "Stopped"
        case .permissionRequired:
            return "Needs Access"
        case let .active(_, isPressed):
            return isPressed ? "Pressed" : "Active"
        case .failed:
            return "Unavailable"
        }
    }

    private var tapStatusColor: Color {
        switch serviceState {
        case .stopped:
            return DoodleTheme.Colors.gray
        case .permissionRequired:
            return DoodleTheme.Colors.orange
        case let .active(mode, _):
            return mode == .activeFilter ? DoodleTheme.Colors.mint : DoodleTheme.Colors.blue
        case .failed:
            return DoodleTheme.Colors.coral
        }
    }
}

extension PermissionsService {
    var microphoneStatusLabel: String {
        switch microphoneStatus {
        case .authorized:
            return "Granted"
        case .notDetermined:
            return "Needed"
        case .denied:
            return "Denied"
        case .restricted:
            return "Restricted"
        }
    }

    var microphoneStatusColor: Color {
        switch microphoneStatus {
        case .authorized:
            return DoodleTheme.Colors.mint
        case .notDetermined:
            return DoodleTheme.Colors.orange
        case .denied, .restricted:
            return DoodleTheme.Colors.coral
        }
    }
}

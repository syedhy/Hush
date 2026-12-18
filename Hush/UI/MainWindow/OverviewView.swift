import SwiftUI

struct OverviewView: View {
    @Bindable var appState: AppState

    @State private var scratchpadText = ""
    @State private var copiedScratchpadFeedback = false
    @State private var copiedLastFeedback = false
    @State private var showRawLastDictation = false
    @FocusState private var isScratchpadFocused: Bool

    private var permissions: PermissionsService { appState.permissionsService }

    private var needsSetupBanner: Bool {
        !permissions.isMicrophoneAuthorized || !permissions.isAccessibilityTrusted
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if needsSetupBanner {
                    compactSetupNeededBanner
                }

                heroCard
                scratchpadCard
            }
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 26)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Home")
        .onAppear {
            appState.permissionsService.refreshAllStatuses()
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

                    VStack(alignment: .leading, spacing: 8) {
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
                }
            }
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
        .background(DoodleTheme.Colors.paperBright, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DoodleTheme.Colors.ink.opacity(0.85), lineWidth: DoodleTheme.Stroke.thin)
        )
    }

    // MARK: - Top Hero Card

    private var heroCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 22) {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            Text(heroHeadline)
                                .font(.system(size: 22, weight: .black, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            activeMicrophoneChip
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text(heroHeadline)
                                .font(.system(size: 21, weight: .black, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            activeMicrophoneChip
                        }
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            shortcutHintItem(
                                trigger: appState.hotkeyService.trigger,
                                label: "Start / Finish"
                            )

                            HStack(spacing: 7) {
                                KeycapView(symbol: "Esc", fontSize: 11.5, horizontalPadding: 9, height: 25)
                                Text("Cancel & Copy")
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            shortcutHintItem(
                                trigger: appState.hotkeyService.trigger,
                                label: "Start / Finish"
                            )

                            HStack(spacing: 7) {
                                KeycapView(symbol: "Esc", fontSize: 11.5, horizontalPadding: 9, height: 25)
                                Text("Cancel & Copy")
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                Spacer(minLength: 10)

                DoodleActionButton(
                    title: primaryActionLabel,
                    symbol: primaryActionIcon,
                    accent: primaryActionAccent,
                    height: 52,
                    fillsWidth: false
                ) {
                    appState.toggleDictation()
                }
                .frame(minWidth: 185)
                .disabled(isProcessingOrInserting)
                .opacity(isProcessingOrInserting ? 0.70 : 1.0)
            }
        }
    }

    private func shortcutHintItem(trigger: HotkeyTrigger, label: String) -> some View {
        HStack(spacing: 7) {
            ShortcutKeycapsView(trigger: trigger, fontSize: 11.5, height: 25)
            Text(label)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private var activeMicrophoneChip: some View {
        let deviceName = appState.audioCaptureService.inputDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = deviceName.isEmpty ? "Automatic Mic" : deviceName

        return HStack(spacing: 5) {
            Image(systemName: "mic.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(DoodleTheme.Colors.coral)
            Text(displayName)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .foregroundStyle(DoodleTheme.Colors.ink)
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(DoodleTheme.Colors.paperWarm, in: Capsule())
        .overlay(Capsule().stroke(DoodleTheme.Colors.ink.opacity(0.75), lineWidth: DoodleTheme.Stroke.thin))
    }

    // MARK: - Generous Dictation Scratchpad

    private var scratchpadCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "pencil.and.outline")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)

                    Text("Dictation Scratchpad")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    if let record = appState.lastDictation, record.rawText != record.finalText {
                        Button {
                            showRawLastDictation.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .bold))
                                Text(showRawLastDictation ? "Original" : "Cleaned")
                                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                showRawLastDictation ? DoodleTheme.Colors.paperWarm : DoodleTheme.Colors.surfaceButter,
                                in: Capsule()
                            )
                            .overlay(Capsule().stroke(DoodleTheme.Colors.ink.opacity(0.8), lineWidth: DoodleTheme.Stroke.thin))
                        }
                        .buttonStyle(DoodlePressStyle())
                        .help("Switch between original and cleaned text for your last dictation")
                    }

                    Spacer(minLength: 8)

                    DoodleCompactButton(
                        title: copiedScratchpadFeedback ? "Copied!" : "Copy",
                        symbol: copiedScratchpadFeedback ? "checkmark" : "doc.on.doc",
                        accent: copiedScratchpadFeedback ? DoodleTheme.Colors.mint : DoodleTheme.Colors.surfaceBlue,
                        height: 32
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
                        height: 32
                    ) {
                        scratchpadText = ""
                    }
                    .disabled(scratchpadText.isEmpty)
                    .opacity(scratchpadText.isEmpty ? 0.45 : 1.0)
                }

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $scratchpadText)
                        .font(.system(size: 15, weight: .regular, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .scrollContentBackground(.hidden)
                        .focused($isScratchpadFocused)
                        .padding(14)
                        .frame(minHeight: 196, maxHeight: 290)

                    if scratchpadText.isEmpty {
                        Text("Click here and press ⌥Space to see your words appear as you speak…")
                            .font(.system(size: 14.5, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.42))
                            .padding(.horizontal, 19)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: DoodleTheme.Radius.card, style: .continuous)
                        .fill(DoodleTheme.Colors.paperWarm.opacity(0.60))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DoodleTheme.Radius.card, style: .continuous)
                        .stroke(
                            isScratchpadFocused ? DoodleTheme.Colors.coral : DoodleTheme.Colors.ink.opacity(0.80),
                            lineWidth: isScratchpadFocused ? 2.25 : 1.75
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
        let showingRaw = showRawLastDictation && record.rawText != record.finalText
        let displayedText = showingRaw ? record.rawText : record.finalText

        return HStack(spacing: 10) {
            OutcomeBadge(outcome: record.outcome)

            Text(showingRaw ? "Original:" : "Latest:")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.62))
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
                accent: copiedLastFeedback ? DoodleTheme.Colors.mint : DoodleTheme.Colors.surfaceButter,
                height: 29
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
        .padding(.vertical, 9)
        .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DoodleTheme.Colors.ink.opacity(0.75), lineWidth: DoodleTheme.Stroke.thin)
        )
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
            return "Finish"
        case .processing, .inserting:
            return "Finishing…"
        case .idle, .notice:
            return "Start Dictating"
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
            return "Finish Setup to Dictate"
        }

        switch appState.dictationCoordinator.state {
        case .arming:
            return "Starting Microphone…"
        case .listening:
            return "Listening — Speak Naturally"
        case .processing, .inserting:
            return "Finishing Dictation…"
        case .idle, .notice:
            break
        }

        switch appState.speechEngineState {
        case .loading:
            return "Preparing Voice Model…"
        case .ready:
            return "Ready to Dictate"
        case .transcribing:
            return "Finishing Dictation…"
        case .unloaded:
            return "On-Device Dictation"
        case .failed:
            return "Check Voice Model"
        }
    }
}

// MARK: - Shared Refined Sketchbook Toggle Row, Permissions & Badges

struct DoodleToggleRow: View {
    let title: String
    let subtitle: String
    var badgeText: String? = nil
    var badgeColor: Color = DoodleTheme.Colors.mint
    @Binding var isOn: Bool
    var accent: Color = DoodleTheme.Colors.mint
    var isDisabled: Bool = false

    var body: some View {
        HStack(spacing: 12) {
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
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(badgeColor.opacity(0.32), in: Capsule())
                            .overlay(Capsule().stroke(DoodleTheme.Colors.ink.opacity(0.75), lineWidth: 1.25))
                    }
                }

                Text(subtitle)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.66))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(accent)
                .controlSize(.regular)
                .disabled(isDisabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DoodleTheme.Colors.ink.opacity(0.78), lineWidth: DoodleTheme.Stroke.thin)
        )
        .opacity(isDisabled ? 0.62 : 1.0)
    }
}

struct PermissionsReadinessCard: View {
    @Bindable var appState: AppState

    private var permissions: PermissionsService { appState.permissionsService }

    var body: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)

                    Text("Permissions")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    HotkeyShortcutBadge(
                        trigger: appState.hotkeyService.trigger,
                        serviceState: appState.hotkeyService.state
                    )

                    Spacer()

                    DoodleCompactButton(
                        title: "Refresh",
                        symbol: "arrow.clockwise",
                        accent: DoodleTheme.Colors.surfaceButter,
                        height: 30
                    ) {
                        appState.refreshPermissionsAndHotkey()
                    }
                }

                VStack(spacing: 10) {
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

                    PermissionActionRow(
                        icon: "accessibility",
                        title: "Accessibility",
                        detail: "Lets ⌥Space work in any app and type text at your cursor.",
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
                }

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
                    .background(DoodleTheme.Colors.surfaceButter, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink.opacity(0.82), lineWidth: DoodleTheme.Stroke.thin)
                    )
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
                    isGranted ? DoodleTheme.Colors.surfaceSage : statusColor.opacity(0.28),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(DoodleTheme.Colors.ink.opacity(0.82), lineWidth: DoodleTheme.Stroke.thin)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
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
                accent: DoodleTheme.Colors.paperBright,
                height: 30,
                action: onOpenSettings
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DoodleTheme.Colors.ink.opacity(0.78), lineWidth: DoodleTheme.Stroke.thin)
        )
    }
}

struct HotkeyShortcutBadge: View {
    let trigger: HotkeyTrigger
    let serviceState: HotkeyServiceState

    var body: some View {
        HStack(spacing: 6) {
            Text(triggerDisplayName)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(DoodleTheme.Colors.ink.opacity(0.8), lineWidth: 1.5))

            StatusPill(label: tapStatusLabel, color: tapStatusColor)
        }
    }

    private var triggerDisplayName: String {
        switch trigger {
        case .optionSpace:
            return "⌥Space"
        case .rightCommand:
            return "Right ⌘"
        case .rightOption:
            return "Right ⌥"
        case .fn:
            return "Fn"
        default:
            return "Custom"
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

struct OutcomeBadge: View {
    let outcome: TextInsertionOutcome

    var body: some View {
        StatusPill(label: label, color: color)
    }

    private var label: String {
        switch outcome {
        case .pasted:
            return "Typed"
        case .copiedToClipboard:
            return "Copied"
        case .failed:
            return "Needs Copy"
        }
    }

    private var color: Color {
        switch outcome {
        case .pasted:
            return DoodleTheme.Colors.mint
        case .copiedToClipboard:
            return DoodleTheme.Colors.blue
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

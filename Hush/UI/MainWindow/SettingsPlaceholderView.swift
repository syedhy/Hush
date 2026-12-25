import AppKit
import Carbon.HIToolbox
import SwiftUI

struct SettingsPlaceholderView: View {
    var appState: AppState? = nil
    var showsPaperBackground: Bool = true

    var body: some View {
        ZStack {
            if showsPaperBackground {
                DoodlePaperBackground()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let appState {
                        DictationModeHeroCard(appState: appState)
                    }

                    writingAndSoundCard

                    if let appState {
                        KeyboardShortcutsSettingsCard(appState: appState)
                        BackgroundAndStartupCard(appState: appState)
                        DictionaryAndSnippetsCard(appState: appState)
                        PermissionsReadinessCard(appState: appState)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 26)
                .frame(maxWidth: 920, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.light)
        .navigationTitle("Settings")
        .frame(
            minWidth: showsPaperBackground ? 640 : 520,
            idealWidth: showsPaperBackground ? 860 : nil,
            minHeight: showsPaperBackground ? 620 : 400,
            idealHeight: showsPaperBackground ? 780 : nil
        )
    }

    // MARK: - Writing & Sound Card

    private var writingAndSoundCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)

                    Text("Writing & Sound")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Spacer()
                }
                .padding(.bottom, 4)

                if let appState {
                    ActiveSettingsRows(appState: appState)
                } else {
                    HStack {
                        Text("Writing & Sound Preferences")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                        Spacer()
                        Text("Open the Hush window to adjust settings")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }
}

// MARK: - Writing & Sound Toggle Rows (Unified Brand Accent)

private struct ActiveSettingsRows: View {
    @Bindable var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DoodleToggleRow(
                title: "Clean up punctuation & grammar",
                subtitle: "Adds punctuation and capitalizes sentences automatically.",
                isOn: $appState.isCleanupEnabled,
                accent: HushTheme.brandAccent
            )

            DoodleRowDivider()

            DoodleToggleRow(
                title: "Remove filler words",
                subtitle: "Cleans up hesitations like “um” and “uh” while speaking.",
                isOn: $appState.removeFillerWords,
                accent: HushTheme.brandAccent,
                isDisabled: !appState.isCleanupEnabled
            )

            DoodleRowDivider()

            DoodleToggleRow(
                title: "Context correction",
                subtitle: appState.isContextualAIAvailable
                    ? "Uses Apple Intelligence on your Mac to polish names and phrasing."
                    : "Requires Apple Intelligence enabled on your Mac.",
                badgeText: appState.isContextualAIAvailable ? "Available" : "Unavailable",
                badgeColor: appState.isContextualAIAvailable ? DoodleTheme.Colors.mint : DoodleTheme.Colors.gray,
                isOn: $appState.isContextualAIEnabled,
                accent: HushTheme.brandAccent,
                isDisabled: !appState.isCleanupEnabled || !appState.isContextualAIAvailable
            )

            DoodleRowDivider()

            DoodleToggleRow(
                title: "Voice editing commands",
                subtitle: "Say \"scratch that\" to delete the last word.",
                isOn: $appState.voiceCommandsEnabled,
                accent: HushTheme.brandAccent
            )

            DoodleRowDivider()

            DoodleToggleRow(
                title: "Append trailing space",
                subtitle: "Adds a space after pasted dictation so consecutive sentences chain naturally.",
                isOn: $appState.appendTrailingSpace,
                accent: HushTheme.brandAccent
            )

            DoodleRowDivider()

            DoodleToggleRow(
                title: "Sound effects",
                subtitle: "Plays soft chimes when listening starts, finishes, or copies.",
                isOn: $appState.isSoundEffectsEnabled,
                accent: HushTheme.brandAccent
            )
        }
    }
}

// MARK: - Defining Dictation Mode Hero Card (Instant Paste vs Live Typing)

private struct DictationModeHeroCard: View {
    @Bindable var appState: AppState

    var body: some View {
        DoodlePanel(background: DoodleTheme.Colors.surfaceButter.opacity(0.65), padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "text.cursor")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(HushTheme.brandAccent)
                        .frame(width: 30, height: 30)
                        .background(DoodleTheme.Colors.surfaceSage, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(HushTheme.brandAccent.opacity(0.35), lineWidth: 1)
                        )

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Dictation Mode")
                            .font(.system(size: 18, weight: .black, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                        Text("Choose how Hush delivers your words — this shapes your whole experience.")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                    }

                    Spacer(minLength: 8)

                    Text(appState.isLiveTypingEnabled ? "Live Typing" : "Instant Paste")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(appState.isLiveTypingEnabled ? DoodleTheme.Colors.ink : HushTheme.brandAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            appState.isLiveTypingEnabled
                                ? DoodleTheme.Colors.surfaceBlue
                                : DoodleTheme.Colors.surfaceSage,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke(
                                    appState.isLiveTypingEnabled
                                        ? DoodleTheme.Colors.blue.opacity(0.45)
                                        : HushTheme.brandAccent.opacity(0.45),
                                    lineWidth: 1
                                )
                        )
                }

                HStack(alignment: .top, spacing: 12) {
                    modeOptionCard(
                        title: "Instant Paste",
                        badge: "Recommended",
                        symbol: "bolt.fill",
                        accent: HushTheme.brandAccent,
                        selectedTint: DoodleTheme.Colors.surfaceSage,
                        description: "Speak freely, then press your shortcut to paste the clean final text all at once.",
                        isSelected: !appState.isLiveTypingEnabled
                    ) {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                            appState.isLiveTypingEnabled = false
                        }
                    }

                    modeOptionCard(
                        title: "Live Typing",
                        badge: "Real-Time",
                        symbol: "character.cursor.ibeam",
                        accent: DoodleTheme.Colors.blue,
                        selectedTint: DoodleTheme.Colors.surfaceBlue,
                        description: "Types words as you speak. Can feel jarring as the AI fixes words in real time, and blocks Enter until finished.",
                        isSelected: appState.isLiveTypingEnabled
                    ) {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                            appState.isLiveTypingEnabled = true
                        }
                    }
                }
            }
        }
    }

    private func modeOptionCard(
        title: String,
        badge: String,
        symbol: String,
        accent: Color,
        selectedTint: Color,
        description: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(isSelected ? accent : DoodleTheme.Colors.ink.opacity(0.55))
                        .frame(width: 26, height: 26)
                        .background(
                            (isSelected ? accent.opacity(0.15) : DoodleTheme.Colors.paperWarm),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )

                    Text(title)
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)

                    Text(badge)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(isSelected ? accent : DoodleTheme.Colors.ink.opacity(0.55))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            (isSelected ? accent.opacity(0.12) : DoodleTheme.Colors.paperWarm),
                            in: Capsule()
                        )

                    Spacer(minLength: 4)

                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(isSelected ? accent : DoodleTheme.Colors.ink.opacity(0.24))
                }

                Text(description)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? selectedTint : DoodleTheme.Colors.paperBright,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(
                        isSelected ? accent : DoodleTheme.Colors.ink.opacity(0.14),
                        lineWidth: isSelected ? 2.0 : 1.0
                    )
            )
            .shadow(
                color: isSelected ? accent.opacity(0.14) : .clear,
                radius: 6,
                x: 0,
                y: 2
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Keyboard Shortcuts Card (Strictly Separate Rows)

private enum ShortcutRecordTarget: Equatable {
    case primary
}

@MainActor
private final class KeyDownMonitorController {
    private var monitor: Any?

    func start(
        onCapture: @escaping @MainActor (HotkeyBinding) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            let modifiers = HotkeyModifiers.from(event.modifierFlags)
            // Always allow standard window close / quit shortcuts through while recording.
            if modifiers.contains(.command),
               !modifiers.contains(.control),
               !modifiers.contains(.option),
               !modifiers.contains(.shift),
               (keyCode == UInt16(kVK_ANSI_W) || keyCode == UInt16(kVK_ANSI_Q)) {
                MainActor.assumeIsolated {
                    onCancel()
                }
                return event
            }
            MainActor.assumeIsolated {
                if keyCode == UInt16(kVK_Escape) {
                    onCancel()
                } else {
                    onCapture(HotkeyBinding(keyCode: keyCode, modifiers: modifiers))
                }
            }
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

private struct KeyboardShortcutsSettingsCard: View {
    @Bindable var appState: AppState

    @State private var recordingTarget: ShortcutRecordTarget?
    @State private var monitorController = KeyDownMonitorController()

    var body: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "keyboard.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.blue)

                    Text("Keyboard Shortcuts")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Spacer()
                }
                .padding(.bottom, 4)

                // Row 1: Start / Finish
                primaryShortcutRow

                DoodleRowDivider()

                // Row 2: Activation mode (Press to toggle vs Hold to talk)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Activation Mode")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Text(appState.shortcutActivationMode.description)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 10)

                    Picker("", selection: $appState.shortcutActivationMode) {
                        ForEach(ShortcutActivationPreference.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 165)
                }
                .padding(.vertical, 8)

                DoodleRowDivider()

                // Row 3: Cancel & Copy (its own clear row)
                cancelAndCopyShortcutRow
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var primaryShortcutRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    primaryShortcutDescription
                    Spacer(minLength: 10)
                    primaryShortcutControls
                }

                VStack(alignment: .leading, spacing: 10) {
                    primaryShortcutDescription
                    primaryShortcutControls
                }
            }

            if let message = appState.hotkeyValidationMessage {
                Text(message)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 8)
    }

    private var primaryShortcutDescription: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Start / Finish")
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .lineLimit(1)

            Text("Press once to start listening, and press again to finish.")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var primaryShortcutControls: some View {
        HStack(spacing: 8) {
            if recordingTarget == .primary {
                recordingBadge
            } else {
                ShortcutPartsKeycapsView(
                    parts: appState.primaryHotkeyBinding.displayParts,
                    fontSize: 12,
                    height: 26
                )
            }

            DoodleCompactButton(
                title: recordingTarget == .primary ? "Cancel" : "Record",
                accent: recordingTarget == .primary ? DoodleTheme.Colors.surfaceButter : DoodleTheme.Colors.yellow,
                height: 29
            ) {
                if recordingTarget == .primary {
                    stopRecording()
                } else {
                    beginRecording(.primary)
                }
            }

            DoodleCompactButton(
                title: "Reset",
                accent: DoodleTheme.Colors.paperWarm,
                height: 29
            ) {
                stopRecording()
                appState.resetPrimaryHotkey()
            }
            .disabled(appState.primaryHotkeyBinding == .defaultPrimary && appState.hotkeyValidationMessage == nil)
            .opacity((appState.primaryHotkeyBinding == .defaultPrimary && appState.hotkeyValidationMessage == nil) ? 0.5 : 1.0)
        }
    }

    private var cancelAndCopyShortcutRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Cancel & Copy")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .lineLimit(1)

                Text("Erases live text and copies what you said")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            KeycapView(symbol: "Esc", fontSize: 12, horizontalPadding: 10, height: 26)
        }
        .padding(.vertical, 8)
    }

    private var recordingBadge: some View {
        Text("Press keys…")
            .font(.system(size: 11.5, weight: .bold, design: .rounded))
            .foregroundStyle(DoodleTheme.Colors.ink)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(DoodleTheme.Colors.surfaceButter, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(DoodleTheme.Colors.orange, lineWidth: 1.5)
            )
    }

    private func beginRecording(_ target: ShortcutRecordTarget) {
        recordingTarget = target
        monitorController.start(
            onCapture: { binding in
                if target == .primary {
                    _ = appState.updatePrimaryHotkey(binding)
                }
                stopRecording()
            },
            onCancel: {
                stopRecording()
            }
        )
    }

    private func stopRecording() {
        monitorController.stop()
        recordingTarget = nil
    }
}

// MARK: - Background & Startup Card

private struct BackgroundAndStartupCard: View {
    @Bindable var appState: AppState

    private var openAtLoginBinding: Binding<Bool> {
        Binding(
            get: { appState.openAtLogin },
            set: { newValue in
                _ = appState.setOpenAtLogin(newValue)
            }
        )
    }

    var body: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "power.circle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(HushTheme.brandAccent)

                    Text("Background & Startup")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Spacer()
                }
                .padding(.bottom, 4)

                DoodleToggleRow(
                    title: "Keep Running in Menu Bar",
                    subtitle: "Closing or quitting keeps Hush ready; use the menu bar's Quit Hush to exit completely.",
                    isOn: $appState.keepRunningInMenuBar,
                    accent: HushTheme.brandAccent
                )

                DoodleRowDivider()

                VStack(alignment: .leading, spacing: 6) {
                    DoodleToggleRow(
                        title: "Open at Login",
                        subtitle: appState.loginItemStatusDescription,
                        isOn: openAtLoginBinding,
                        accent: HushTheme.brandAccent
                    )

                    if appState.loginItemNeedsApproval {
                        HStack(spacing: 10) {
                            Text("macOS needs your approval in System Settings to start Hush automatically.")
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.75))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            DoodleCompactButton(
                                title: "Open System Settings",
                                accent: DoodleTheme.Colors.yellow,
                                height: 28
                            ) {
                                appState.openLoginItemsSettings()
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(DoodleTheme.Colors.surfaceButter, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if let error = appState.loginItemError {
                        Text(error)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.coral)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                DoodleRowDivider()

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Unload Idle Speech Model")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Text("Automatically frees RAM after inactivity. Reloads on your next shortcut press.")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 10)

                    Picker("", selection: $appState.modelUnloadTimeout) {
                        ForEach(ModelUnloadTimeout.allCases) { timeout in
                            Text(timeout.displayName).tag(timeout)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 195)
                }
                .padding(.vertical, 8)

                DoodleRowDivider()

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Recording Retention")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Text("How long to keep audio clips for Recent playback. Favorites are always kept.")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 10)

                    Picker("", selection: $appState.recordingRetentionPeriod) {
                        ForEach(RecordingRetentionPeriod.allCases) { period in
                            Text(period.displayName).tag(period)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 165)

                    DoodleCompactButton(
                        title: "Folder",
                        symbol: "folder",
                        accent: DoodleTheme.Colors.paperWarm,
                        height: 28
                    ) {
                        appState.openRecordingsFolder()
                    }
                }
                .padding(.vertical, 8)

                DoodleRowDivider()

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Floating Pill Position")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Text("Moves the floating listening pill back to its default spot on your screen.")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 10)

                    DoodleCompactButton(
                        title: "Reset Position",
                        accent: DoodleTheme.Colors.paperWarm,
                        height: 30
                    ) {
                        appState.resetPillPosition()
                    }
                }
                .padding(.vertical, 8)

                DoodleRowDivider()

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Setup Guide")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Text("Walk through permissions, model selection, and a quick mic test again.")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.64))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 10)

                    DoodleCompactButton(
                        title: "Run Setup",
                        symbol: "arrow.counterclockwise",
                        accent: DoodleTheme.Colors.surfaceButter,
                        height: 30
                    ) {
                        appState.reopenOnboarding()
                    }
                }
                .padding(.vertical, 8)
            }
        }
    }
}

// MARK: - Dictionary & Snippets Card

private enum VocabularyFilterKind: String, CaseIterable, Identifiable {
    case all
    case spelling
    case snippet

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all:
            return "All"
        case .spelling:
            return "Spelling"
        case .snippet:
            return "Snippet"
        }
    }

    func matches(_ entry: VocabularyEntry) -> Bool {
        switch self {
        case .all:
            return true
        case .spelling:
            return entry.kind == .spelling
        case .snippet:
            return entry.kind == .snippet
        }
    }
}

private func vocabularyCountLabel(_ count: Int) -> String {
    count == 1 ? "1 entry" : "\(count) entries"
}

private struct DictionaryAndSnippetsCard: View {
    @Bindable var appState: AppState

    @State private var spokenInput = ""
    @State private var replacementInput = ""
    @State private var selectedKind: VocabularyKind = .spelling
    @State private var searchQuery = ""
    @State private var filterKind: VocabularyFilterKind = .all
    @State private var editingEntry: VocabularyEntry?
    @State private var isShowingManageAllSheet = false

    var body: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "text.book.closed.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.orange)

                    Text("Dictionary & Snippets")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    if !appState.vocabularyEntries.isEmpty {
                        Text(vocabularyCountLabel(appState.vocabularyEntries.count))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(DoodleTheme.Colors.paperWarm, in: Capsule())
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if appState.vocabularyEntries.count > 6 {
                        DoodleCompactButton(
                            title: "Manage All",
                            symbol: "arrow.up.left.and.arrow.down.right",
                            accent: DoodleTheme.Colors.paperWarm,
                            height: 28
                        ) {
                            isShowingManageAllSheet = true
                        }
                    }
                }

                Text("Fix names and technical terms, or expand short spoken phrases into full text.")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.66))
                    .fixedSize(horizontal: false, vertical: true)

                VocabularyManagerContent(
                    appState: appState,
                    spokenInput: $spokenInput,
                    replacementInput: $replacementInput,
                    selectedKind: $selectedKind,
                    searchQuery: $searchQuery,
                    filterKind: $filterKind,
                    editingEntry: $editingEntry,
                    fillsSheetHeight: false
                )
            }
        }
        .sheet(item: $editingEntry) { entry in
            VocabularyEditorSheet(entry: entry) { updated in
                appState.updateVocabularyEntry(updated)
            }
        }
        .sheet(isPresented: $isShowingManageAllSheet) {
            ManageVocabularySheet(appState: appState)
        }
    }
}

private struct VocabularyManagerContent: View {
    @Bindable var appState: AppState

    @Binding var spokenInput: String
    @Binding var replacementInput: String
    @Binding var selectedKind: VocabularyKind
    @Binding var searchQuery: String
    @Binding var filterKind: VocabularyFilterKind
    @Binding var editingEntry: VocabularyEntry?
    var fillsSheetHeight: Bool

    private var canAddEntry: Bool {
        !spokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !replacementInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isFiltering: Bool {
        filterKind != .all || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var filteredEntries: [VocabularyEntry] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return appState.vocabularyEntries.filter { entry in
            guard filterKind.matches(entry) else { return false }
            guard !needle.isEmpty else { return true }
            return entry.spoken.localizedCaseInsensitiveContains(needle) ||
                entry.replacement.localizedCaseInsensitiveContains(needle)
        }
    }

    private var countSummary: String {
        let total = appState.vocabularyEntries.count
        let shown = filteredEntries.count
        if isFiltering {
            return "\(shown) of \(vocabularyCountLabel(total))"
        }
        return vocabularyCountLabel(total)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Inline Add form (wraps gracefully on narrow windows)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    spokenField
                    Text("→")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.45))
                    replacementField
                    kindPicker
                    addButton
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        spokenField
                        Text("→")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.45))
                        replacementField
                    }
                    HStack(spacing: 8) {
                        kindPicker
                        Spacer()
                        addButton
                    }
                }
            }

            if !appState.vocabularyEntries.isEmpty {
                searchAndFilterBar
            }

            DoodleRowDivider()

            entriesListBody
        }
    }

    private var searchAndFilterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                searchField
                filterChips
                Spacer(minLength: 4)
                countCaption
            }

            VStack(alignment: .leading, spacing: 8) {
                searchField
                HStack(spacing: 6) {
                    filterChips
                    Spacer(minLength: 4)
                    countCaption
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.45))

            TextField("Search entries…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink)

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.4))
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(minWidth: 165)
        .background(DoodleTheme.Colors.paperWarm.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
        )
    }

    private var filterChips: some View {
        HStack(spacing: 5) {
            ForEach(VocabularyFilterKind.allCases) { kind in
                let isSelected = filterKind == kind
                Button {
                    filterKind = kind
                } label: {
                    Text(kind.displayName)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(isSelected ? DoodleTheme.Colors.ink : DoodleTheme.Colors.ink.opacity(0.68))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            isSelected ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.paperWarm.opacity(0.55),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke(
                                    isSelected ? HushTheme.brandAccent : HushTheme.hairline,
                                    lineWidth: isSelected ? DoodleTheme.Stroke.thin : DoodleTheme.Stroke.hairline
                                )
                        )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
    }

    private var countCaption: some View {
        Text(countSummary)
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.54))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var entriesListBody: some View {
        if appState.vocabularyEntries.isEmpty {
            HStack(spacing: 6) {
                Text("No entries yet. Try adding a snippet like")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.58))
                Text("\"my email\" → you@example.com")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.75))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(maxHeight: fillsSheetHeight ? .infinity : nil, alignment: .top)
        } else if filteredEntries.isEmpty {
            HStack(spacing: 10) {
                Text("No matching entries.")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.6))

                if isFiltering {
                    DoodleCompactButton(
                        title: "Clear filters",
                        accent: DoodleTheme.Colors.paperWarm,
                        height: 26
                    ) {
                        searchQuery = ""
                        filterKind = .all
                    }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(maxHeight: fillsSheetHeight ? .infinity : nil, alignment: .top)
        } else if fillsSheetHeight {
            ScrollView {
                lazyEntriesStack
                    .padding(.trailing, 4)
            }
            .frame(maxHeight: .infinity)
        } else if filteredEntries.count > 5 {
            ScrollView {
                lazyEntriesStack
                    .padding(.trailing, 4)
            }
            .frame(height: 280)
        } else {
            lazyEntriesStack
        }
    }

    private var lazyEntriesStack: some View {
        let entries = filteredEntries
        return LazyVStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                    DoodleRowDivider()
                }
                VocabularyRowView(
                    entry: entry,
                    onToggle: { appState.toggleVocabularyEntry(id: entry.id) },
                    onEdit: { editingEntry = entry },
                    onDelete: { appState.deleteVocabularyEntry(id: entry.id) }
                )
            }
        }
    }

    private var spokenField: some View {
        TextField("Spoken phrase", text: $spokenInput)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(DoodleTheme.Colors.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minWidth: 120)
            .background(DoodleTheme.Colors.paperWarm.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
            )
            .onSubmit {
                submitEntry()
            }
    }

    private var replacementField: some View {
        TextField("Replacement", text: $replacementInput)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(DoodleTheme.Colors.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minWidth: 130)
            .background(DoodleTheme.Colors.paperWarm.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
            )
            .onSubmit {
                submitEntry()
            }
    }

    private var kindPicker: some View {
        Picker("Kind", selection: $selectedKind) {
            ForEach(VocabularyKind.allCases, id: \.self) { kind in
                Text(kind.displayName).tag(kind)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(width: 146)
    }

    private var addButton: some View {
        DoodleCompactButton(
            title: "Add",
            symbol: "plus",
            accent: canAddEntry ? DoodleTheme.Colors.yellow : DoodleTheme.Colors.paperWarm,
            height: 31
        ) {
            submitEntry()
        }
        .disabled(!canAddEntry)
        .opacity(canAddEntry ? 1.0 : 0.5)
    }

    private func submitEntry() {
        guard canAddEntry else { return }
        appState.addVocabularyEntry(
            spoken: spokenInput,
            replacement: replacementInput,
            kind: selectedKind
        )
        spokenInput = ""
        replacementInput = ""
    }
}

private struct VocabularyRowView: View {
    let entry: VocabularyEntry
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var toggleBinding: Binding<Bool> {
        Binding(
            get: { entry.isEnabled },
            set: { _ in onToggle() }
        )
    }

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: toggleBinding)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(HushTheme.brandAccent)
                .controlSize(.small)
                .accessibilityLabel("Enable \(entry.spoken)")

            Text(entry.kind.displayName)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.8))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    entry.kind == .snippet
                        ? DoodleTheme.Colors.blue.opacity(0.18)
                        : DoodleTheme.Colors.yellow.opacity(0.28),
                    in: Capsule()
                )
                .fixedSize(horizontal: true, vertical: false)

            Text("\(entry.spoken) → \(entry.replacement)")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(entry.isEnabled ? DoodleTheme.Colors.ink : DoodleTheme.Colors.ink.opacity(0.45))
                .lineLimit(2)
                .textSelection(.enabled)

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.6))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Edit entry")
                .accessibilityLabel("Edit \(entry.spoken)")

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.55))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove entry")
                .accessibilityLabel("Remove \(entry.spoken)")
            }
        }
        .padding(.vertical, 7)
    }
}

private struct VocabularyEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let entry: VocabularyEntry
    let onSave: (VocabularyEntry) -> Void

    @State private var spoken: String
    @State private var replacement: String
    @State private var kind: VocabularyKind
    @State private var isEnabled: Bool

    init(entry: VocabularyEntry, onSave: @escaping (VocabularyEntry) -> Void) {
        self.entry = entry
        self.onSave = onSave
        _spoken = State(initialValue: entry.spoken)
        _replacement = State(initialValue: entry.replacement)
        _kind = State(initialValue: entry.kind)
        _isEnabled = State(initialValue: entry.isEnabled)
    }

    private var canSave: Bool {
        !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            DoodlePaperBackground()

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "pencil.line")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.orange)
                    Text("Edit Entry")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                    Spacer()
                }

                DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Spoken phrase")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                            TextField("Spoken phrase", text: $spoken)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(DoodleTheme.Colors.paperWarm.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
                                )
                                .onSubmit { saveAndDismiss() }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text("Replacement")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                            TextField("Replacement", text: $replacement)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(DoodleTheme.Colors.paperWarm.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(HushTheme.hairline, lineWidth: DoodleTheme.Stroke.hairline)
                                )
                                .onSubmit { saveAndDismiss() }
                        }

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Type")
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                                Picker("Kind", selection: $kind) {
                                    ForEach(VocabularyKind.allCases, id: \.self) { value in
                                        Text(value.displayName).tag(value)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 160)
                            }

                            Spacer()

                            Toggle(isOn: $isEnabled) {
                                Text("Enabled")
                                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink)
                            }
                            .toggleStyle(.switch)
                            .tint(HushTheme.brandAccent)
                            .controlSize(.small)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Spacer()

                    DoodleCompactButton(
                        title: "Cancel",
                        accent: DoodleTheme.Colors.paperWarm,
                        height: 31
                    ) {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)

                    DoodleCompactButton(
                        title: "Save",
                        accent: canSave ? DoodleTheme.Colors.yellow : DoodleTheme.Colors.paperWarm,
                        height: 31,
                        showsStrongBorder: canSave
                    ) {
                        saveAndDismiss()
                    }
                    .disabled(!canSave)
                    .opacity(canSave ? 1.0 : 0.5)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
        }
        .preferredColorScheme(.light)
        .frame(width: 420)
    }

    private func saveAndDismiss() {
        guard canSave else { return }
        onSave(
            VocabularyEntry(
                id: entry.id,
                spoken: spoken,
                replacement: replacement,
                kind: kind,
                isEnabled: isEnabled
            )
        )
        dismiss()
    }
}

private struct ManageVocabularySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    @State private var spokenInput = ""
    @State private var replacementInput = ""
    @State private var selectedKind: VocabularyKind = .spelling
    @State private var searchQuery = ""
    @State private var filterKind: VocabularyFilterKind = .all
    @State private var editingEntry: VocabularyEntry?

    var body: some View {
        ZStack {
            DoodlePaperBackground()

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "text.book.closed.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.orange)

                    Text("Dictionary & Snippets")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)

                    Text(vocabularyCountLabel(appState.vocabularyEntries.count))
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DoodleTheme.Colors.paperWarm, in: Capsule())

                    Spacer()

                    DoodleCompactButton(
                        title: "Done",
                        accent: DoodleTheme.Colors.yellow,
                        height: 30,
                        showsStrongBorder: true
                    ) {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }

                DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 18) {
                    VocabularyManagerContent(
                        appState: appState,
                        spokenInput: $spokenInput,
                        replacementInput: $replacementInput,
                        selectedKind: $selectedKind,
                        searchQuery: $searchQuery,
                        filterKind: $filterKind,
                        editingEntry: $editingEntry,
                        fillsSheetHeight: true
                    )
                }
            }
            .padding(20)
        }
        .preferredColorScheme(.light)
        .frame(minWidth: 540, idealWidth: 640, minHeight: 460, idealHeight: 540)
        .sheet(item: $editingEntry) { entry in
            VocabularyEditorSheet(entry: entry) { updated in
                appState.updateVocabularyEntry(updated)
            }
        }
    }
}

import SwiftUI

struct SettingsPlaceholderView: View {
    var appState: AppState? = nil

    var body: some View {
        ZStack {
            DoodlePaperBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    preferencesCard
                    microphoneAndShortcutCard

                    if let appState {
                        PermissionsReadinessCard(appState: appState)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 6)
                .padding(.bottom, 26)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.light)
        .navigationTitle("Settings")
        .frame(minWidth: 520, minHeight: 400)
    }

    // MARK: - Plain-English Dictation & Sound Preferences

    private var preferencesCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)

                    Text("Writing & Sound")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Spacer()

                    StatusPill(label: "Private on Mac", color: DoodleTheme.Colors.mint)
                }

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
                    .padding(14)
                    .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink.opacity(0.78), lineWidth: DoodleTheme.Stroke.thin)
                    )
                }
            }
        }
    }

    // MARK: - Microphone & Shortcut Card

    private var microphoneAndShortcutCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "mic.and.signal.meter.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.blue)

                    Text("Microphone & Shortcut")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Spacer()
                }

                if let appState {
                    MicrophoneSelectorRow(appState: appState)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        shortcutDescription
                        Spacer(minLength: 10)
                        shortcutBadges
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        shortcutDescription
                        shortcutBadges
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(DoodleTheme.Colors.ink.opacity(0.78), lineWidth: DoodleTheme.Stroke.thin)
                )
            }
        }
    }

    private var shortcutDescription: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Keyboard Shortcut")
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .lineLimit(1)

            Text("Press ⌥Space to start talking, and press ⌥Space again to finish. Press Esc to cancel and copy.")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var shortcutBadges: some View {
        HStack(spacing: 8) {
            ShortcutKeycapsView(
                trigger: appState?.hotkeyService.trigger ?? .optionSpace,
                fontSize: 11.5,
                height: 25
            )
            KeycapView(symbol: "Esc", fontSize: 11.5, horizontalPadding: 9, height: 25)
        }
    }
}

private struct ActiveSettingsRows: View {
    @Bindable var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DoodleToggleRow(
                title: "Smart Formatting",
                subtitle: "Adds punctuation and capitalizes sentences automatically.",
                isOn: $appState.isCleanupEnabled,
                accent: DoodleTheme.Colors.mint
            )

            DoodleToggleRow(
                title: "Context Correction",
                subtitle: appState.isContextualAIAvailable
                    ? "Uses Apple Intelligence on your Mac to polish names and phrasing."
                    : "Requires Apple Intelligence enabled on your Mac.",
                badgeText: appState.isContextualAIAvailable ? "Available" : "Unavailable",
                badgeColor: appState.isContextualAIAvailable ? DoodleTheme.Colors.mint : DoodleTheme.Colors.gray,
                isOn: $appState.isContextualAIEnabled,
                accent: DoodleTheme.Colors.yellow,
                isDisabled: !appState.isCleanupEnabled || !appState.isContextualAIAvailable
            )

            DoodleToggleRow(
                title: "Remove Filler Words",
                subtitle: "Cleans up hesitations like “um” and “uh” while speaking.",
                isOn: $appState.removeFillerWords,
                accent: DoodleTheme.Colors.blue,
                isDisabled: !appState.isCleanupEnabled
            )

            DoodleToggleRow(
                title: "Sound Effects",
                subtitle: "Plays soft chimes when listening starts, finishes, or copies.",
                isOn: $appState.isSoundEffectsEnabled,
                accent: DoodleTheme.Colors.coral
            )
        }
    }
}

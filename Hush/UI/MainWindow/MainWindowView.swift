import AppKit
import SwiftUI

// MARK: - Refined Sketchbook Paper & Ink Design System

enum DoodleTheme {
    enum Colors {
        static let ink = Color(red: 0.169, green: 0.169, blue: 0.188)          // #2B2B30
        static let paper = Color(red: 0.969, green: 0.957, blue: 0.925)        // #F7F4EC
        static let paperBright = Color(red: 1.000, green: 0.992, blue: 0.976)  // #FFFDF9
        static let paperWarm = Color(red: 0.953, green: 0.937, blue: 0.894)    // #F3EFE4
        static let yellow = Color(red: 0.961, green: 0.769, blue: 0.263)       // #F5C443 (warm butter)
        static let mint = Color(red: 0.349, green: 0.722, blue: 0.537)         // #59B889 (muted sage)
        static let coral = Color(red: 0.910, green: 0.435, blue: 0.361)        // #E86F5C (warm coral)
        static let blue = Color(red: 0.365, green: 0.612, blue: 0.925)         // #5D9CEC (soft slate-blue)
        static let orange = Color(red: 0.949, green: 0.569, blue: 0.286)       // #F29149
        static let pink = Color(red: 0.890, green: 0.451, blue: 0.651)
        static let gray = Color(red: 0.680, green: 0.680, blue: 0.660)

        // Distinct soft tinted section surfaces for crisp card & row hierarchy
        static let surfaceSage = Color(red: 0.922, green: 0.965, blue: 0.941)
        static let surfaceButter = Color(red: 0.992, green: 0.965, blue: 0.886)
        static let surfaceCoral = Color(red: 0.992, green: 0.933, blue: 0.922)
        static let surfaceBlue = Color(red: 0.925, green: 0.953, blue: 0.992)
    }

    enum Spacing {
        static let compact: CGFloat = 10
        static let standard: CGFloat = 16
        static let roomy: CGFloat = 22
        static let section: CGFloat = 26
    }

    enum Radius {
        static let control: CGFloat = 12
        static let button: CGFloat = 14
        static let card: CGFloat = 16
        static let panel: CGFloat = 20
    }

    enum Stroke {
        static let hairline: CGFloat = 1.25
        static let thin: CGFloat = 1.5
        static let standard: CGFloat = 1.75
        static let bold: CGFloat = 2.0
    }
}

enum HushTheme {
    static let coral = DoodleTheme.Colors.coral
    static let tangerine = DoodleTheme.Colors.orange
    static let apricot = DoodleTheme.Colors.yellow
    static let mint = DoodleTheme.Colors.mint
    static let blue = DoodleTheme.Colors.blue
    static let ink = DoodleTheme.Colors.ink

    static let brandGradient = LinearGradient(
        colors: [coral, apricot, mint],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let hairline = DoodleTheme.Colors.ink.opacity(0.14)
    static let cornerRadius: CGFloat = DoodleTheme.Radius.panel
}

// MARK: - Sketchbook Paper & Refined Card Surfaces

struct DoodlePaperBackground: View {
    var body: some View {
        ZStack {
            DoodleTheme.Colors.paper
                .ignoresSafeArea()

            Canvas { context, size in
                let lineColor = DoodleTheme.Colors.ink.opacity(0.032)

                for y in stride(from: 24.0, through: size.height, by: 28.0) {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(path, with: .color(lineColor), lineWidth: 1)
                }

                for x in stride(from: 24.0, through: size.width, by: 28.0) {
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(path, with: .color(lineColor), lineWidth: 1)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }
}

struct DoodlePanel<Content: View>: View {
    let background: Color
    let cornerRadius: CGFloat
    let padding: CGFloat
    @ViewBuilder let content: Content

    init(
        background: Color = DoodleTheme.Colors.paperBright,
        cornerRadius: CGFloat = DoodleTheme.Radius.panel,
        padding: CGFloat = 20,
        @ViewBuilder content: () -> Content
    ) {
        self.background = background
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                DoodlePanelBackground(background: background, cornerRadius: cornerRadius)
            }
    }
}

struct DoodlePanelBackground: View {
    let background: Color
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(background)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(DoodleTheme.Colors.ink.opacity(0.88), lineWidth: DoodleTheme.Stroke.standard)
            )
            .shadow(color: DoodleTheme.Colors.ink.opacity(0.06), radius: 6, x: 0, y: 2)
    }
}

// MARK: - Refined Sketchbook Buttons & Controls

struct DoodlePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.74), value: configuration.isPressed)
    }
}

struct DoodleIconButton: View {
    let symbol: String
    var accent: Color = DoodleTheme.Colors.paperBright
    var size: CGFloat = 38
    let accessibilityLabel: String
    var accessibilityIdentifier: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.40, weight: .bold))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .frame(width: size, height: size)
                .background(accent, in: Circle())
                .overlay {
                    Circle()
                        .stroke(DoodleTheme.Colors.ink.opacity(0.88), lineWidth: DoodleTheme.Stroke.standard)
                }
                .shadow(color: DoodleTheme.Colors.ink.opacity(0.06), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(DoodlePressStyle())
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(accessibilityIdentifier ?? accessibilityLabel)
    }
}

struct DoodleActionButton: View {
    let title: String
    var symbol: String? = "arrow.right"
    var accent: Color = DoodleTheme.Colors.yellow
    var height: CGFloat = 52
    var fillsWidth: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .bold))
                }

                Text(title)
                    .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if fillsWidth {
                    Spacer(minLength: 4)
                }
            }
            .foregroundStyle(DoodleTheme.Colors.ink)
            .padding(.horizontal, 20)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: height)
            .background {
                RoundedRectangle(cornerRadius: DoodleTheme.Radius.button, style: .continuous)
                    .fill(accent)
                    .shadow(color: DoodleTheme.Colors.ink.opacity(0.08), radius: 5, x: 0, y: 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: DoodleTheme.Radius.button, style: .continuous)
                    .stroke(DoodleTheme.Colors.ink, lineWidth: DoodleTheme.Stroke.standard)
            }
            .contentShape(RoundedRectangle(cornerRadius: DoodleTheme.Radius.button, style: .continuous))
        }
        .buttonStyle(DoodlePressStyle())
    }
}

struct DoodleCompactButton: View {
    let title: String
    var symbol: String? = nil
    var accent: Color = DoodleTheme.Colors.paperBright
    var height: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11.5, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(DoodleTheme.Colors.ink)
            .padding(.horizontal, 12)
            .frame(height: height)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent)
                    .shadow(color: DoodleTheme.Colors.ink.opacity(0.05), radius: 3, x: 0, y: 1.5)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(DoodleTheme.Colors.ink.opacity(0.88), lineWidth: DoodleTheme.Stroke.standard)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(DoodlePressStyle())
    }
}

struct ScribbleUnderline: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 2, y: rect.midY - 0.5))
        path.addCurve(
            to: CGPoint(x: rect.maxX - 2, y: rect.midY + 0.5),
            control1: CGPoint(x: rect.width * 0.30, y: rect.maxY),
            control2: CGPoint(x: rect.width * 0.68, y: rect.minY)
        )
        return path
    }
}

/// Brand mark rendering `Image("HushLogo")` from `Assets.xcassets`,
/// with a refined fallback microphone/wave glyph if needed.
struct HushBrandMark: View {
    var size: CGFloat = 44
    var cornerRadius: CGFloat = 11

    var body: some View {
        Group {
            if NSImage(named: "HushLogo") != nil {
                Image("HushLogo")
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(DoodleTheme.Colors.paperBright)
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .stroke(DoodleTheme.Colors.ink, lineWidth: DoodleTheme.Stroke.standard)
                        )

                    Image(systemName: "mic.fill")
                        .font(.system(size: size * 0.44, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Clean high-contrast status capsule used across all 4 tabs.
struct StatusPill: View {
    let label: String
    let color: Color
    var isPulsing: Bool = false

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .overlay(Circle().stroke(DoodleTheme.Colors.ink, lineWidth: 1.25))
                .scaleEffect(isPulsing && pulse ? 1.22 : 0.92)
                .onAppear {
                    guard isPulsing else { return }
                    withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                        pulse = true
                    }
                }

            Text(label)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.22), in: Capsule())
        .overlay(
            Capsule()
                .stroke(DoodleTheme.Colors.ink.opacity(0.85), lineWidth: DoodleTheme.Stroke.thin)
        )
    }
}

/// Crisp warm-cream keycap badge.
struct KeycapView: View {
    let symbol: String
    var fontSize: CGFloat = 12
    var horizontalPadding: CGFloat = 9
    var height: CGFloat = 26

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        Text(symbol)
            .font(.system(size: fontSize, weight: .bold, design: .rounded))
            .foregroundStyle(DoodleTheme.Colors.ink)
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: height, minHeight: height)
            .background(DoodleTheme.Colors.paperWarm, in: shape)
            .overlay(shape.stroke(DoodleTheme.Colors.ink.opacity(0.85), lineWidth: DoodleTheme.Stroke.thin))
            .shadow(color: DoodleTheme.Colors.ink.opacity(0.06), radius: 2, x: 0, y: 1.5)
    }
}

/// Renders a `HotkeyTrigger` as discrete keycaps.
struct ShortcutKeycapsView: View {
    let trigger: HotkeyTrigger
    var fontSize: CGFloat = 12
    var height: CGFloat = 26

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(keySymbols.enumerated()), id: \.offset) { _, symbol in
                KeycapView(
                    symbol: symbol,
                    fontSize: fontSize,
                    horizontalPadding: symbol.count > 2 ? 10 : 8,
                    height: height
                )
            }
        }
        .fixedSize()
    }

    private var keySymbols: [String] {
        switch trigger {
        case .optionSpace:
            return ["⌥", "Space"]
        case .rightCommand:
            return ["Right ⌘"]
        case .rightOption:
            return ["Right ⌥"]
        case .fn:
            return ["Fn"]
        case let .keyCombo(keyCode, modifiers):
            var parts: [String] = []
            if modifiers.contains(.control) { parts.append("⌃") }
            if modifiers.contains(.option) { parts.append("⌥") }
            if modifiers.contains(.shift) { parts.append("⇧") }
            if modifiers.contains(.command) { parts.append("⌘") }
            if modifiers.contains(.fn) { parts.append("Fn") }
            parts.append("Key \(keyCode)")
            return parts
        case let .modifierOnly(keyCode, _):
            return ["Key \(keyCode)"]
        }
    }
}

// MARK: - Single-Canvas Sketchbook Shell with 4 Navbar Tabs

private struct TopNavTab: Identifiable {
    let section: NavigationSection
    let title: String
    let icon: String
    let accent: Color

    var id: NavigationSection { section }

    static let primaryTabs: [TopNavTab] = [
        TopNavTab(section: .overview, title: "Home", icon: "house.fill", accent: DoodleTheme.Colors.yellow),
        TopNavTab(section: .history, title: "Recent", icon: "clock.arrow.circlepath", accent: DoodleTheme.Colors.blue),
        TopNavTab(section: .diagnostics, title: "Test Mic", icon: "waveform.and.mic", accent: DoodleTheme.Colors.mint),
        TopNavTab(section: .settings, title: "Settings", icon: "gearshape.fill", accent: DoodleTheme.Colors.coral)
    ]
}

struct MainWindowView: View {
    @Bindable var appState: AppState
    let appDelegate: AppDelegate

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ZStack {
            DoodlePaperBackground()

            VStack(spacing: 0) {
                topSketchHeader

                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .preferredColorScheme(.light)
        .frame(minWidth: 740, idealWidth: 840, minHeight: 540, idealHeight: 620)
        .onAppear {
            appDelegate.registerWindowActions(
                openMainWindow: {
                    openWindow(id: "main")
                },
                openSettings: {
                    openSettings()
                }
            )
            appState.isMainWindowOpen = true
            appState.audioCaptureService.refreshInputDevices()
        }
    }

    private var topSketchHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            // Left: Brand Logo + Wordmark
            HStack(spacing: 10) {
                HushBrandMark(size: 42, cornerRadius: 10)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text("Hush")
                            .font(.system(size: 23, weight: .black, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Text("Private")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DoodleTheme.Colors.surfaceSage, in: Capsule())
                            .overlay(Capsule().stroke(DoodleTheme.Colors.ink.opacity(0.75), lineWidth: 1.25))
                    }

                    ScribbleUnderline()
                        .stroke(DoodleTheme.Colors.coral, style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
                        .frame(width: 82, height: 6)
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 8)

            // Center: 4 Clean Navbar Tabs (Home, Recent, Test Mic, Settings)
            HStack(spacing: 4) {
                ForEach(TopNavTab.primaryTabs) { tab in
                    TopTabPillButton(
                        tab: tab,
                        isSelected: appState.selectedSection == tab.section
                    ) {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.76)) {
                            appState.selectedSection = tab.section
                        }
                    }
                }
            }
            .padding(4)
            .background(DoodleTheme.Colors.paperWarm, in: Capsule())
            .overlay(Capsule().stroke(DoodleTheme.Colors.ink.opacity(0.88), lineWidth: DoodleTheme.Stroke.standard))
            .shadow(color: DoodleTheme.Colors.ink.opacity(0.06), radius: 4, x: 0, y: 2)
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 8)

            // Right: Live Readiness Pill
            let readiness = currentReadiness
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    appState.selectedSection = readiness.destination
                }
            } label: {
                StatusPill(
                    label: readiness.label,
                    color: readiness.color,
                    isPulsing: readiness.isPulsing
                )
                .contentShape(Capsule())
            }
            .buttonStyle(DoodlePressStyle())
            .fixedSize(horizontal: true, vertical: false)
            .help(readiness.helpText)
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedSection {
        case .overview:
            OverviewView(appState: appState)
        case .history:
            HistoryPlaceholderView(appState: appState)
        case .diagnostics:
            DiagnosticsView(appState: appState)
        case .settings:
            SettingsPlaceholderView(appState: appState)
        }
    }

    private var currentReadiness: (
        label: String,
        color: Color,
        isPulsing: Bool,
        destination: NavigationSection,
        helpText: String
    ) {
        switch appState.dictationCoordinator.state {
        case .arming:
            return ("Starting Mic…", DoodleTheme.Colors.yellow, true, .overview, "Starting microphone")
        case .listening:
            return ("Listening…", DoodleTheme.Colors.coral, true, .overview, "Press ⌥Space to finish, or Esc to cancel & copy")
        case .processing, .inserting:
            return ("Finishing…", DoodleTheme.Colors.orange, true, .overview, "Processing your speech on this Mac")
        case .idle, .notice:
            break
        }

        let permissions = appState.permissionsService
        if !permissions.isMicrophoneAuthorized || !permissions.isAccessibilityTrusted {
            return ("Setup Needed", DoodleTheme.Colors.yellow, false, .overview, "Allow Microphone and Accessibility access")
        }
        switch appState.hotkeyService.state {
        case .permissionRequired, .failed:
            return ("Shortcut Off", DoodleTheme.Colors.yellow, false, .settings, "Refresh permissions or relaunch Hush")
        case .stopped, .active:
            break
        }

        switch appState.modelManager.state {
        case .checking, .downloading, .verifying:
            return ("Preparing Model…", DoodleTheme.Colors.yellow, true, .diagnostics, "Checking or downloading the voice model")
        case .failed:
            return ("Model Issue", DoodleTheme.Colors.coral, false, .diagnostics, "Check your voice model in Test Mic")
        case .idle:
            return ("Download Model", DoodleTheme.Colors.yellow, false, .diagnostics, "Open Test Mic to download the voice model")
        case .ready:
            break
        }

        switch appState.speechEngineState {
        case .loading:
            return ("Preparing Voice…", DoodleTheme.Colors.yellow, true, .diagnostics, "Loading the on-device voice model")
        case .transcribing:
            return ("Finishing…", DoodleTheme.Colors.coral, true, .overview, "Turning speech into text on your Mac")
        case .ready:
            return ("Ready · ⌥Space", DoodleTheme.Colors.mint, false, .overview, "Press ⌥Space anywhere to dictate")
        case .unloaded:
            return ("Standby · ⌥Space", DoodleTheme.Colors.yellow, false, .diagnostics, "Voice model is ready on disk")
        case .failed:
            return ("Model Issue", DoodleTheme.Colors.coral, false, .diagnostics, "Check your voice model in Test Mic")
        }
    }
}

private struct TopTabPillButton: View {
    let tab: TopNavTab
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: tab.icon)
                    .font(.system(size: 11.5, weight: .bold))
                Text(tab.title)
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(DoodleTheme.Colors.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 6.5)
            .background {
                if isSelected {
                    Capsule()
                        .fill(tab.accent)
                        .overlay(Capsule().stroke(DoodleTheme.Colors.ink, lineWidth: DoodleTheme.Stroke.thin))
                } else if isHovering {
                    Capsule()
                        .fill(DoodleTheme.Colors.ink.opacity(0.07))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(DoodlePressStyle())
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

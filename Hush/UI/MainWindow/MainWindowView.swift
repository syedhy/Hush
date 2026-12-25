import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Refined Sketchbook Paper & Ink Design System

enum DoodleTheme {
    enum Colors {
        static let ink = Color(red: 0.169, green: 0.169, blue: 0.188)          // #2B2B30
        static let paper = Color(red: 0.969, green: 0.957, blue: 0.925)        // #F7F4EC
        static let paperBright = Color(red: 1.000, green: 0.992, blue: 0.976)  // #FFFDF9
        static let paperWarm = Color(red: 0.953, green: 0.937, blue: 0.894)    // #F3EFE4
        static let yellow = Color(red: 0.961, green: 0.769, blue: 0.263)       // #F5C443 (warm butter)
        static let mint = Color(red: 0.349, green: 0.722, blue: 0.537)         // #59B889 (muted sage)
        static let brandAccent = Color(red: 0.247, green: 0.639, blue: 0.424)  // #3FA36C (unified toggle green)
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
        static let hairline: CGFloat = 1.0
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
    static let brandAccent = DoodleTheme.Colors.brandAccent
    static let blue = DoodleTheme.Colors.blue
    static let ink = DoodleTheme.Colors.ink

    static let brandGradient = LinearGradient(
        colors: [coral, apricot, mint],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let hairline = DoodleTheme.Colors.ink.opacity(0.11)
    static let rowTint = DoodleTheme.Colors.paperWarm.opacity(0.55)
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
                    .stroke(DoodleTheme.Colors.ink.opacity(0.86), lineWidth: DoodleTheme.Stroke.standard)
            )
            .shadow(color: DoodleTheme.Colors.ink.opacity(0.06), radius: 6, x: 0, y: 2)
    }
}

/// Subtle hairline divider for separating rows inside a single bordered `DoodlePanel`.
struct DoodleRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(HushTheme.hairline)
            .frame(height: 1)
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
                        .stroke(DoodleTheme.Colors.ink.opacity(0.75), lineWidth: DoodleTheme.Stroke.thin)
                }
                .shadow(color: DoodleTheme.Colors.ink.opacity(0.05), radius: 3, x: 0, y: 1.5)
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
    var accent: Color = DoodleTheme.Colors.paperWarm
    var height: CGFloat = 32
    var showsStrongBorder: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5.5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(DoodleTheme.Colors.ink)
            .padding(.horizontal, 11)
            .frame(height: height)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(accent)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(
                        showsStrongBorder ? DoodleTheme.Colors.ink.opacity(0.82) : DoodleTheme.Colors.ink.opacity(0.18),
                        lineWidth: showsStrongBorder ? DoodleTheme.Stroke.thin : DoodleTheme.Stroke.hairline
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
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

/// Brand mark rendering transparent `Image("HushLogo")` from `Assets.xcassets`,
/// with a refined fallback waveform glyph if needed.
struct HushBrandMark: View {
    var size: CGFloat = 44
    var cornerRadius: CGFloat = 10
    var useMonochrome: Bool = false

    var body: some View {
        let assetName = useMonochrome ? "HushLogoMono" : "HushLogo"
        Group {
            if NSImage(named: assetName) != nil {
                Image(assetName)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.56, weight: .bold))
                    .foregroundStyle(useMonochrome ? DoodleTheme.Colors.ink : DoodleTheme.Colors.coral)
            }
        }
        .frame(width: size, height: size)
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
                .frame(width: 7.5, height: 7.5)
                .scaleEffect(isPulsing && pulse ? 1.25 : 0.92)
                .onAppear {
                    updatePulseAnimation(isPulsing)
                }
                .onChange(of: isPulsing) { _, nextValue in
                    updatePulseAnimation(nextValue)
                }

            Text(label)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.20), in: Capsule())
        .overlay(
            Capsule()
                .stroke(DoodleTheme.Colors.ink.opacity(0.16), lineWidth: DoodleTheme.Stroke.hairline)
        )
    }

    private func updatePulseAnimation(_ shouldPulse: Bool) {
        if shouldPulse {
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                pulse = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.15)) {
                pulse = false
            }
        }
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
            .overlay(shape.stroke(DoodleTheme.Colors.ink.opacity(0.26), lineWidth: DoodleTheme.Stroke.hairline))
            .shadow(color: DoodleTheme.Colors.ink.opacity(0.05), radius: 1.5, x: 0, y: 1)
    }
}

/// Renders an array of shortcut key parts as discrete keycaps.
struct ShortcutPartsKeycapsView: View {
    let parts: [String]
    var fontSize: CGFloat = 12
    var height: CGFloat = 26

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, symbol in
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
}

/// Renders a `HotkeyTrigger` as discrete keycaps.
struct ShortcutKeycapsView: View {
    let trigger: HotkeyTrigger
    var fontSize: CGFloat = 12
    var height: CGFloat = 26

    var body: some View {
        ShortcutPartsKeycapsView(
            parts: trigger.keySymbols,
            fontSize: fontSize,
            height: height
        )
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
        TopNavTab(section: .diagnostics, title: NavigationSection.diagnostics.title, icon: NavigationSection.diagnostics.systemImage, accent: DoodleTheme.Colors.mint),
        TopNavTab(section: .settings, title: "Settings", icon: "gearshape.fill", accent: DoodleTheme.Colors.coral)
    ]
}

struct MainWindowView: View {
    @Bindable var appState: AppState
    let appDelegate: AppDelegate

    @Environment(\.openWindow) private var openWindow
    @State private var copiedFileResultFeedback = false

    var body: some View {
        ZStack {
            DoodlePaperBackground()

            VStack(spacing: 0) {
                topSketchHeader

                if shouldShowFileTranscriptionBanner {
                    fileTranscriptionBanner
                        .padding(.horizontal, 24)
                        .padding(.bottom, 10)
                        .frame(maxWidth: 920)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if appState.isAudioDropTargeted {
                audioDropOverlay
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: appState.isAudioDropTargeted)
        .animation(.easeOut(duration: 0.2), value: shouldShowFileTranscriptionBanner)
        .preferredColorScheme(.light)
        .frame(minWidth: 640, idealWidth: 860, minHeight: 540, idealHeight: 680)
        .onDrop(of: [.fileURL], isTargeted: $appState.isAudioDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .onAppear {
            appDelegate.registerWindowActions(
                openMainWindow: {
                    openWindow(id: "main")
                },
                openSettings: {
                    appState.selectedSection = .settings
                    appDelegate.openMainWindow()
                }
            )
            appState.isMainWindowOpen = true
            appState.audioCaptureService.refreshInputDevices()
        }
        .sheet(isPresented: $appState.isShowingOnboarding) {
            OnboardingView(appState: appState)
        }
    }

    private var shouldShowFileTranscriptionBanner: Bool {
        appState.isTranscribingFile || appState.fileTranscriptionResult != nil || appState.fileTranscriptionError != nil
    }

    // MARK: - Header

    private var topSketchHeader: some View {
        ViewThatFits(in: .horizontal) {
            // Wide single-row header
            HStack(alignment: .center, spacing: 14) {
                brandLockup
                Spacer(minLength: 10)
                navTabsBar
                Spacer(minLength: 10)
                readinessButton
            }

            // Narrow two-row responsive header
            VStack(spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    brandLockup
                    Spacer(minLength: 8)
                    readinessButton
                }

                navTabsBar
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: 920)
    }

    private var brandLockup: some View {
        Text("Hush")
            .font(.system(size: 27, weight: .black, design: .rounded))
            .foregroundStyle(DoodleTheme.Colors.ink)
            .lineLimit(1)
            .padding(.bottom, 4)
            .overlay(alignment: .bottom) {
                ScribbleUnderline()
                    .stroke(DoodleTheme.Colors.coral, style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
                    .frame(height: 6)
                    .padding(.horizontal, 1)
            }
            .fixedSize(horizontal: true, vertical: false)
    }

    private var navTabsBar: some View {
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
        .overlay(Capsule().stroke(DoodleTheme.Colors.ink.opacity(0.86), lineWidth: DoodleTheme.Stroke.standard))
        .shadow(color: DoodleTheme.Colors.ink.opacity(0.06), radius: 4, x: 0, y: 2)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var readinessButton: some View {
        let readiness = currentReadiness
        return Button {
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

    // MARK: - Global Audio File Transcription Banner & Drop Overlay

    private var fileTranscriptionBanner: some View {
        DoodlePanel(
            background: appState.fileTranscriptionError != nil
                ? DoodleTheme.Colors.surfaceCoral
                : (appState.fileTranscriptionResult != nil ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.paperBright),
            cornerRadius: DoodleTheme.Radius.card,
            padding: 14
        ) {
            if appState.isTranscribingFile {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)

                        Text("Transcribing audio file on your Mac…")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        Text("\(Int((appState.fileTranscriptionProgress * 100).rounded()))%")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.75))

                        DoodleCompactButton(
                            title: "Cancel",
                            symbol: "xmark",
                            accent: DoodleTheme.Colors.paperBright,
                            height: 28
                        ) {
                            appState.cancelFileTranscription()
                        }
                    }

                    ProgressView(value: appState.fileTranscriptionProgress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(HushTheme.brandAccent)
                }
            } else if let result = appState.fileTranscriptionResult {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: result.speechDetected ? "checkmark.circle.fill" : "waveform")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(result.speechDetected ? HushTheme.brandAccent : DoodleTheme.Colors.orange)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(result.fileName)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Text(formattedFileSummary(result))
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.66))
                        }

                        Spacer(minLength: 8)

                        if !result.text.isEmpty {
                            DoodleCompactButton(
                                title: copiedFileResultFeedback ? "Copied!" : "Copy",
                                symbol: copiedFileResultFeedback ? "checkmark" : "doc.on.doc",
                                accent: copiedFileResultFeedback ? DoodleTheme.Colors.mint.opacity(0.45) : DoodleTheme.Colors.paperBright,
                                height: 28
                            ) {
                                if appState.copyTextToClipboard(result.text) {
                                    copiedFileResultFeedback = true
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .seconds(1.5))
                                        copiedFileResultFeedback = false
                                    }
                                }
                            }
                        }

                        DoodleCompactButton(
                            title: "Dismiss",
                            accent: DoodleTheme.Colors.paperBright,
                            height: 28
                        ) {
                            copiedFileResultFeedback = false
                            appState.clearFileTranscriptionResult()
                        }
                    }

                    if result.text.isEmpty {
                        Text("No speech was detected in this file.")
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                    } else {
                        ScrollView(.vertical) {
                            Text(result.text)
                                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxHeight: 130)
                        .padding(10)
                        .background(DoodleTheme.Colors.paperBright.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            } else if let error = appState.fileTranscriptionError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.coral)

                    Text(error)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    DoodleCompactButton(
                        title: "Dismiss",
                        accent: DoodleTheme.Colors.paperBright,
                        height: 28
                    ) {
                        appState.clearFileTranscriptionResult()
                    }
                }
            }
        }
    }

    private var audioDropOverlay: some View {
        ZStack {
            DoodleTheme.Colors.paper.opacity(0.84)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(HushTheme.brandAccent)

                Text("Drop audio file to transcribe")
                    .font(.system(size: 22, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)

                Text("M4A, WAV, MP3, AIFF, CAF, FLAC, AAC, or OGG — stays privately on your Mac")
                    .font(.system(size: 13.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                    .multilineTextAlignment(.center)
            }
            .padding(36)
            .background(DoodleTheme.Colors.paperBright.opacity(0.95), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(HushTheme.brandAccent, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
            )
            .shadow(color: DoodleTheme.Colors.ink.opacity(0.08), radius: 14, x: 0, y: 6)
            .padding(32)
        }
        .allowsHitTesting(false)
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        let coordinatorState = appState
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let directURL = item as? URL {
                url = directURL
            } else if let nsURL = item as? NSURL {
                url = nsURL as URL
            } else {
                url = nil
            }
            guard let url else { return }
            Task { @MainActor in
                coordinatorState.transcribeAudioFile(at: url)
            }
        }
        return true
    }

    private func formattedFileSummary(_ result: AudioFileTranscriptionResult) -> String {
        let audioSeconds = max(0, Int(result.audioDuration.rounded()))
        let durationText: String
        if audioSeconds >= 60 {
            let minutes = audioSeconds / 60
            let secs = audioSeconds % 60
            durationText = secs == 0 ? "\(minutes) min audio" : "\(minutes)m \(secs)s audio"
        } else {
            durationText = "\(audioSeconds)s audio"
        }
        return result.speechDetected ? "\(durationText) · Saved to Recent" : durationText
    }

    // MARK: - Detail Routing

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
            SettingsPlaceholderView(appState: appState, showsPaperBackground: false)
        }
    }

    private var currentReadiness: (
        label: String,
        color: Color,
        isPulsing: Bool,
        destination: NavigationSection,
        helpText: String
    ) {
        let shortcut = appState.primaryHotkeyBinding.displayString

        switch appState.dictationCoordinator.state {
        case .arming:
            return ("Starting Mic…", DoodleTheme.Colors.yellow, true, .overview, "Starting microphone")
        case .listening:
            return ("Listening…", DoodleTheme.Colors.coral, true, .overview, "Press \(shortcut) to finish, or Esc to cancel & copy")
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
            return ("Model Issue", DoodleTheme.Colors.coral, false, .diagnostics, "Check your voice model in Audio & Models")
        case .idle:
            return ("Download Model", DoodleTheme.Colors.yellow, false, .diagnostics, "Open Audio & Models to download a voice model")
        case .ready:
            break
        }

        switch appState.speechEngineState {
        case .loading:
            return ("Preparing Voice…", DoodleTheme.Colors.yellow, true, .diagnostics, "Loading the on-device voice model")
        case .transcribing:
            return ("Finishing…", DoodleTheme.Colors.coral, true, .overview, "Turning speech into text on your Mac")
        case .ready:
            return ("Ready · \(shortcut)", DoodleTheme.Colors.mint, false, .overview, "Press \(shortcut) anywhere to dictate")
        case .unloaded:
            return ("Standby · \(shortcut)", DoodleTheme.Colors.yellow, false, .diagnostics, "Voice model is ready on disk")
        case .failed:
            return ("Model Issue", DoodleTheme.Colors.coral, false, .diagnostics, "Check your voice model in Audio & Models")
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
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

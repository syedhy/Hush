import AppKit
import SwiftUI

/// Minimal refined-sketchbook floating dictation pill driven by `HUDViewModel`.
struct FloatingHUDView: View {
    let viewModel: HUDViewModel

    @State private var copiedNoticeFeedback = false
    @State private var isDragging = false

    private static let card = DoodleTheme.Colors.paperBright
    private static let surfaceTint = DoodleTheme.Colors.paperWarm
    private static let ink = DoodleTheme.Colors.ink
    private static let coral = DoodleTheme.Colors.coral
    private static let butter = DoodleTheme.Colors.yellow
    private static let sage = DoodleTheme.Colors.mint

    var body: some View {
        if viewModel.phase.isVisible {
            Group {
                if isNoticePhase {
                    let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
                    cardContent
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .frame(minWidth: 290, maxWidth: 400, alignment: .center)
                        .background {
                            cleanPillBackground(shape: shape)
                                .overlay {
                                    DragCursorOverlay(isDragging: isDragging)
                                        .clipShape(shape)
                                }
                        }
                        .contentShape(shape)
                } else if case .listening = viewModel.phase {
                    let shape = Capsule()
                    cardContent
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .frame(minWidth: 168, maxWidth: 206, minHeight: 44, alignment: .center)
                        .background {
                            cleanPillBackground(shape: shape)
                                .overlay {
                                    DragCursorOverlay(isDragging: isDragging)
                                        .clipShape(shape)
                                }
                        }
                        .contentShape(shape)
                } else if case .arming = viewModel.phase {
                    let shape = Capsule()
                    cardContent
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .frame(minWidth: 168, maxWidth: 206, minHeight: 44, alignment: .leading)
                        .background {
                            cleanPillBackground(shape: shape)
                                .overlay {
                                    DragCursorOverlay(isDragging: isDragging)
                                        .clipShape(shape)
                                }
                        }
                        .contentShape(shape)
                } else if case .processing = viewModel.phase {
                    let shape = Capsule()
                    cardContent
                        .padding(.horizontal, 15)
                        .padding(.vertical, 9)
                        .frame(minWidth: 150, maxWidth: 210, minHeight: 44, alignment: .leading)
                        .background {
                            cleanPillBackground(shape: shape)
                                .overlay {
                                    DragCursorOverlay(isDragging: isDragging)
                                        .clipShape(shape)
                                }
                        }
                        .contentShape(shape)
                } else {
                    let shape = Capsule()
                    cardContent
                        .padding(.horizontal, 15)
                        .padding(.vertical, 9)
                        .frame(minWidth: 160, maxWidth: 270, minHeight: 44, alignment: .leading)
                        .background {
                            cleanPillBackground(shape: shape)
                                .overlay {
                                    DragCursorOverlay(isDragging: isDragging)
                                        .clipShape(shape)
                                }
                        }
                        .contentShape(shape)
                }
            }
            // Generous 24pt outer padding keeps the soft drop shadow unclipped inside the borderless NSPanel.
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
            .onChange(of: viewModel.phase) { _, nextPhase in
                if copiedNoticeFeedback {
                    copiedNoticeFeedback = false
                }
                if !nextPhase.isVisible {
                    cancelDragIfActive()
                }
            }
            .onDisappear {
                cancelDragIfActive()
            }
        }
    }

    private var pillDragGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { _ in
                if !isDragging {
                    isDragging = true
                    viewModel.onDragBegan?()
                }
                viewModel.onDragChanged?()
            }
            .onEnded { _ in
                if isDragging {
                    isDragging = false
                    viewModel.onDragEnded?()
                }
            }
    }

    private func cancelDragIfActive() {
        guard isDragging else { return }
        isDragging = false
        viewModel.onDragCancelled?()
    }

    @ViewBuilder
    private func cleanPillBackground<S: InsettableShape>(shape: S) -> some View {
        shape
            .fill(Self.card)
            .overlay(
                shape
                    .stroke(Self.ink, lineWidth: 2)
            )
            .shadow(color: Self.ink.opacity(0.14), radius: 10, x: 0, y: 4)
            .contentShape(shape)
            .gesture(pillDragGesture)
    }

    private var isNoticePhase: Bool {
        if case .notice = viewModel.phase { return true }
        return false
    }

    @ViewBuilder
    private var cardContent: some View {
        switch viewModel.phase {
        case .hidden:
            EmptyView()
        case .arming:
            armingContent
        case let .listening(elapsedSeconds, _):
            listeningContent(elapsedSeconds: elapsedSeconds)
        case .processing:
            processingContent
        case let .success(message):
            successContent(message: message)
        case let .notice(title, detail, style, recoverableText):
            noticeContent(
                title: title,
                detail: detail,
                style: style,
                recoverableText: recoverableText
            )
        }
    }

    private var armingContent: some View {
        HStack(spacing: 10) {
            LiveRecordingDot(color: Self.coral, ink: Self.ink)

            Text("Starting…")
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .foregroundStyle(Self.ink)
                .lineLimit(1)

            Spacer(minLength: 6)

            Text("0:00")
                .font(.system(size: 13.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(Self.ink.opacity(0.65))
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Starting dictation")
    }

    private func listeningContent(elapsedSeconds: TimeInterval) -> some View {
        HStack(spacing: 10) {
            LiveRecordingDot(color: Self.coral, ink: Self.ink)

            CompactAcousticWaveform(
                levels: viewModel.levelHistory,
                coral: Self.coral,
                butter: Self.butter,
                sage: Self.sage,
                ink: Self.ink
            )

            Text(Self.formatDuration(elapsedSeconds))
                .font(.system(size: 13.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(Self.ink)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening")
        .accessibilityValue(Self.formatDuration(elapsedSeconds))
    }

    private var processingContent: some View {
        HStack(spacing: 10) {
            CleanProgressRing(coral: Self.coral, sage: Self.sage, ink: Self.ink)

            Text("Finishing…")
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .foregroundStyle(Self.ink)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Finishing dictation")
    }

    private func successContent(message: String) -> some View {
        HStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(Self.sage)
                    .frame(width: 22, height: 22)
                    .overlay(Circle().stroke(Self.ink, lineWidth: 1.75))
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .black))
                    .foregroundStyle(Self.ink)
            }

            Text(message)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .foregroundStyle(Self.ink)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
    }

    private func noticeContent(
        title: String,
        detail: String?,
        style: HUDNoticeStyle,
        recoverableText: String?
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack(alignment: .center) {
                Circle()
                    .fill(noticeColor(for: style))
                    .frame(width: 26, height: 26)
                    .overlay(Circle().stroke(Self.ink, lineWidth: 1.75))
                Image(systemName: noticeIconName(for: style))
                    .font(.system(size: 12, weight: .black))
                    .foregroundStyle(Self.ink)
                    .frame(width: 26, height: 26, alignment: .center)
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Self.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Self.ink.opacity(0.72))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if let recoverableText {
                    Button {
                        viewModel.onCopyRecovery?(recoverableText)
                        copiedNoticeFeedback = true
                    } label: {
                        HStack(spacing: 4) {
                            if copiedNoticeFeedback {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            Text(copiedNoticeFeedback ? "Copied" : "Copy")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(Self.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            copiedNoticeFeedback ? Self.sage : Self.butter,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke(Self.ink, lineWidth: 1.75)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(DoodlePressStyle())
                    .accessibilityLabel(copiedNoticeFeedback ? "Copied transcript" : "Copy transcript")
                    .accessibilityHint("Copies the recovered dictation text to the clipboard")
                }

                dismissXButton(accessibilityLabel: "Dismiss notice", help: "Dismiss") {
                    viewModel.onDismiss?()
                }
            }
        }
    }

    private func dismissXButton(
        accessibilityLabel: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Self.ink)
                .frame(width: 26, height: 26)
                .background(Self.surfaceTint, in: Circle())
                .overlay(
                    Circle()
                        .stroke(Self.ink, lineWidth: 1.75)
                )
                .contentShape(Circle())
        }
        .buttonStyle(DoodlePressStyle())
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }

    private func noticeIconName(for style: HUDNoticeStyle) -> String {
        switch style {
        case .info:
            return "info"
        case .warning, .error:
            return "exclamationmark"
        }
    }

    private func noticeColor(for style: HUDNoticeStyle) -> Color {
        switch style {
        case .info, .warning:
            return Self.butter
        case .error:
            return Self.coral
        }
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let totalSeconds = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let minutes = totalSeconds / 60
        let remainder = totalSeconds % 60
        return String(format: "%d:%02d", minutes, remainder)
    }
}

// MARK: - Minimal Pill Indicators & 8-Bar Waveform

private struct LiveRecordingDot: View {
    let color: Color
    let ink: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isGlowing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(isGlowing ? 0.34 : 0.14))
                .frame(width: 18, height: 18)
                .scaleEffect(isGlowing ? 1.18 : 0.90)

            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
                .overlay(Circle().stroke(ink, lineWidth: 1.6))
        }
        .frame(width: 18, height: 18)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                isGlowing = true
            }
        }
    }
}

private struct CleanProgressRing: View {
    let coral: Color
    let sage: Color
    let ink: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotationDegrees: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(ink.opacity(0.14), lineWidth: 2.5)

            Circle()
                .trim(from: 0.08, to: 0.72)
                .stroke(
                    AngularGradient(
                        colors: [coral, sage],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                )
                .rotationEffect(.degrees(rotationDegrees))
        }
        .frame(width: 18, height: 18)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                rotationDegrees = 360
            }
        }
    }
}

/// Compact 8-bar voice-reactive waveform matching the refined sketchbook palette.
private struct CompactAcousticWaveform: View {
    let levels: [Float]
    let coral: Color
    let butter: Color
    let sage: Color
    let ink: Color

    private static let displayBarCount = HUDViewModel.waveformSampleCount

    var body: some View {
        let samples = condensedSamples

        HStack(spacing: 4) {
            ForEach(samples.indices, id: \.self) { index in
                let raw = CGFloat(samples[index].isFinite ? min(max(samples[index], 0), 1) : 0)
                let perceptual = pow(raw, 0.48)
                let barHeight = 6.0 + (18.0 * perceptual)
                let fill = barColor(for: index)

                Capsule(style: .continuous)
                    .fill(fill)
                    .overlay(Capsule(style: .continuous).stroke(ink, lineWidth: 1.4))
                    .frame(width: 5, height: barHeight)
            }
        }
        .frame(height: 24, alignment: .center)
        .animation(.easeOut(duration: 0.07), value: levels)
    }

    private func barColor(for index: Int) -> Color {
        switch index % 3 {
        case 0:
            return coral
        case 1:
            return butter
        default:
            return sage
        }
    }

    private var condensedSamples: [Float] {
        let recent = Array(levels.suffix(Self.displayBarCount))
        if recent.count == Self.displayBarCount {
            return recent
        }
        return Array(repeating: 0, count: Self.displayBarCount - recent.count) + recent
    }
}

/// Transparent cursor-tracking overlay showing subtle grab feedback (`openHand`/`closedHand`)
/// on the visible pill without mutating the global `NSCursor` stack or stealing clicks.
private struct DragCursorOverlay: NSViewRepresentable {
    let isDragging: Bool

    func makeNSView(context: Context) -> DragCursorTrackingView {
        let view = DragCursorTrackingView()
        view.isDragging = isDragging
        return view
    }

    func updateNSView(_ nsView: DragCursorTrackingView, context: Context) {
        nsView.isDragging = isDragging
    }
}

@MainActor
private final class DragCursorTrackingView: NSView {
    var isDragging: Bool = false {
        didSet {
            guard oldValue != isDragging else { return }
            updateCursorIfPointerInside()
        }
    }

    private var trackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Never intercept mouse clicks or drags; SwiftUI handles gestures directly.
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        (isDragging ? NSCursor.closedHand : NSCursor.openHand).set()
    }

    override func mouseEntered(with event: NSEvent) {
        (isDragging ? NSCursor.closedHand : NSCursor.openHand).set()
    }

    override func mouseExited(with event: NSEvent) {
        // Do not force NSCursor.arrow.set() here; AppKit automatically restores
        // the underlying app's cursor (e.g. an I-beam in a text field).
    }

    private func updateCursorIfPointerInside() {
        guard let window else { return }
        let pointInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let localPoint = convert(pointInWindow, from: nil)
        if bounds.contains(localPoint) || isDragging {
            (isDragging ? NSCursor.closedHand : NSCursor.openHand).set()
        }
    }
}

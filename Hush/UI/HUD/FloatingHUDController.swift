import AppKit
import SwiftUI

/// Controls the non-activating floating HUD lifecycle, screen placement,
/// smooth resizing, and generation-guarded auto-hide timers.
@MainActor
final class FloatingHUDController: AppResource {
    enum Timing {
        static let successAutoHideSeconds: TimeInterval = 1.2
        static let noticeAutoHideSeconds: TimeInterval = 4.5
        static let recoverableNoticeAutoHideSeconds: TimeInterval = 7.0
    }

    let viewModel: HUDViewModel
    let panel: FloatingHUDPanel
    let hostingView: NSHostingView<FloatingHUDView>

    private(set) var hudGeneration: UInt64 = 0
    private var autoHideTask: Task<Void, Never>?

    init(viewModel: HUDViewModel = HUDViewModel()) {
        self.viewModel = viewModel
        self.panel = FloatingHUDPanel()
        let rootView = FloatingHUDView(viewModel: viewModel)
        let hostingView = FloatingHUDHostingView(rootView: rootView)
        hostingView.sizingOptions = [.intrinsicContentSize]
        self.hostingView = hostingView
        self.panel.contentView = hostingView

        if viewModel.onDismiss == nil {
            viewModel.onDismiss = { [weak self] in
                self?.hideImmediately()
            }
        }
    }

    func showArming() {
        viewModel.resetLevelHistory()
        viewModel.liveTranscriptPreview = ""
        transition(to: .arming, autoHideAfter: nil)
    }

    func updateListening(elapsed: TimeInterval, level: Float) {
        let clampedElapsed = elapsed.isFinite ? max(0, elapsed) : 0
        let clampedLevel = level.isFinite ? min(max(level, 0), 1) : 0
        viewModel.appendAudioLevel(clampedLevel)
        let nextPhase = HUDPhase.listening(elapsedSeconds: clampedElapsed, audioLevel: clampedLevel)

        if case .listening = viewModel.phase {
            viewModel.phase = nextPhase
            if !panel.isVisible {
                presentPanel(repositionToActiveScreen: true)
            } else {
                resizeCurrentPanelIfNeeded()
            }
        } else {
            transition(to: nextPhase, autoHideAfter: nil)
        }
    }

    func updateLiveTranscriptPreview(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard viewModel.liveTranscriptPreview != trimmed else { return }
        viewModel.liveTranscriptPreview = trimmed
        if panel.isVisible {
            resizeCurrentPanelIfNeeded()
        }
    }

    func showProcessing() {
        viewModel.resetLevelHistory()
        viewModel.liveTranscriptPreview = ""
        transition(to: .processing, autoHideAfter: nil)
    }

    func showSuccess(_ message: String = "Inserted") {
        viewModel.resetLevelHistory()
        viewModel.liveTranscriptPreview = ""
        transition(
            to: .success(message: message),
            autoHideAfter: Timing.successAutoHideSeconds
        )
    }

    func showNotice(
        title: String,
        detail: String? = nil,
        style: HUDNoticeStyle = .info,
        recoverableText: String? = nil,
        autoHideAfter: TimeInterval? = nil
    ) {
        viewModel.resetLevelHistory()
        viewModel.liveTranscriptPreview = ""
        let resolvedAutoHide = autoHideAfter ?? (
            recoverableText != nil
                ? Timing.recoverableNoticeAutoHideSeconds
                : Timing.noticeAutoHideSeconds
        )

        transition(
            to: .notice(
                title: title,
                detail: detail,
                style: style,
                recoverableText: recoverableText
            ),
            autoHideAfter: resolvedAutoHide
        )
    }

    func hideImmediately() {
        autoHideTask?.cancel()
        autoHideTask = nil
        hudGeneration &+= 1
        viewModel.resetLevelHistory()
        viewModel.liveTranscriptPreview = ""
        viewModel.phase = .hidden
        panel.orderOut(nil)
    }

    func stopAndCleanUp() {
        hideImmediately()
    }

    private func transition(to phase: HUDPhase, autoHideAfter: TimeInterval?) {
        autoHideTask?.cancel()
        autoHideTask = nil
        hudGeneration &+= 1
        viewModel.phase = phase
        presentPanel(repositionToActiveScreen: !panel.isVisible)

        if let autoHideAfter, autoHideAfter > 0 {
            scheduleAutoHide(after: autoHideAfter)
        }
    }

    private func scheduleAutoHide(after seconds: TimeInterval) {
        let targetGeneration = hudGeneration
        autoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled,
                  let self,
                  self.hudGeneration == targetGeneration else {
                return
            }
            self.hideImmediately()
        }
    }

    private func presentPanel(repositionToActiveScreen: Bool) {
        let fittingSize = measuredFittingSize()
        let screen = repositionToActiveScreen
            ? activeScreen()
            : (panel.screen ?? activeScreen())
        let targetFrame = centeredBottomFrame(for: fittingSize, on: screen)

        if panel.isVisible {
            applyFrame(targetFrame, animated: true)
        } else {
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()
        }
    }

    private func resizeCurrentPanelIfNeeded() {
        let fittingSize = measuredFittingSize()
        let currentSize = panel.frame.size
        guard abs(fittingSize.width - currentSize.width) > 1.0 ||
                abs(fittingSize.height - currentSize.height) > 1.0 else {
            return
        }

        let screen = panel.screen ?? activeScreen()
        let targetFrame = centeredBottomFrame(for: fittingSize, on: screen)
        applyFrame(targetFrame, animated: false)
    }

    private func measuredFittingSize() -> NSSize {
        hostingView.invalidateIntrinsicContentSize()
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        return NSSize(
            width: max(ceil(size.width), 1),
            height: max(ceil(size.height), 1)
        )
    }

    private func applyFrame(_ frame: NSRect, animated: Bool) {
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.setFrame(frame, display: true)
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        if let mouseScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return mouseScreen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func centeredBottomFrame(for size: NSSize, on screen: NSScreen?) -> NSRect {
        guard let visibleFrame = screen?.visibleFrame else {
            return NSRect(origin: panel.frame.origin, size: size)
        }

        let horizontalMargin: CGFloat = 12
        let bottomOffset: CGFloat = 24

        let minX = visibleFrame.minX + horizontalMargin
        let maxX = max(minX, visibleFrame.maxX - size.width - horizontalMargin)
        let centeredX = visibleFrame.midX - (size.width / 2.0)
        let clampedX = min(max(centeredX, minX), maxX).rounded()

        let maxY = max(visibleFrame.minY, visibleFrame.maxY - size.height)
        let rawY = visibleFrame.minY + bottomOffset
        let clampedY = min(max(rawY, visibleFrame.minY), maxY).rounded()

        return NSRect(x: clampedX, y: clampedY, width: size.width, height: size.height)
    }
}

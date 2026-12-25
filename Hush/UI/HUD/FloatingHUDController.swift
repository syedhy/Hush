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

    static let customOriginXKey = "hudCustomOriginX"
    static let customOriginYKey = "hudCustomOriginY"

    let viewModel: HUDViewModel
    let panel: FloatingHUDPanel
    let hostingView: NSHostingView<FloatingHUDView>

    private let userDefaults: UserDefaults
    private(set) var hudGeneration: UInt64 = 0
    private var autoHideTask: Task<Void, Never>?
    private var dragStartMouseLocation: NSPoint?
    private var dragStartPanelOrigin: NSPoint?

    var hasCustomPosition: Bool {
        savedCustomOrigin != nil
    }

    var savedCustomOrigin: NSPoint? {
        guard userDefaults.object(forKey: Self.customOriginXKey) != nil,
              userDefaults.object(forKey: Self.customOriginYKey) != nil else {
            return nil
        }
        let x = userDefaults.double(forKey: Self.customOriginXKey)
        let y = userDefaults.double(forKey: Self.customOriginYKey)
        guard x.isFinite, y.isFinite else { return nil }
        return NSPoint(x: x, y: y)
    }

    init(
        viewModel: HUDViewModel = HUDViewModel(),
        userDefaults: UserDefaults = .standard
    ) {
        self.viewModel = viewModel
        self.userDefaults = userDefaults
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
        if viewModel.onDragBegan == nil {
            viewModel.onDragBegan = { [weak self] in
                self?.beginDrag()
            }
        }
        if viewModel.onDragChanged == nil {
            viewModel.onDragChanged = { [weak self] in
                self?.updateDrag()
            }
        }
        if viewModel.onDragEnded == nil {
            viewModel.onDragEnded = { [weak self] in
                self?.endDrag()
            }
        }
        if viewModel.onDragCancelled == nil {
            viewModel.onDragCancelled = { [weak self] in
                self?.cancelDrag()
            }
        }
    }

    /// Clears the saved custom pill position and returns the HUD to default bottom-center placement.
    func resetPosition() {
        cancelDrag()
        userDefaults.removeObject(forKey: Self.customOriginXKey)
        userDefaults.removeObject(forKey: Self.customOriginYKey)
        guard panel.isVisible else { return }
        let fittingSize = measuredFittingSize()
        let screen = panel.screen ?? activeScreen()
        let targetFrame = centeredBottomFrame(for: fittingSize, on: screen)
        applyFrame(targetFrame, animated: true)
    }

    /// Begins tracking a pointer drag using screen coordinates so window movement never oscillates.
    func beginDrag(at mouseLocation: NSPoint = NSEvent.mouseLocation) {
        guard mouseLocation.x.isFinite, mouseLocation.y.isFinite else { return }
        dragStartMouseLocation = mouseLocation
        dragStartPanelOrigin = panel.frame.origin
    }

    /// Moves the panel smoothly to follow the pointer while clamping strictly inside the target screen's visible frame.
    func updateDrag(to mouseLocation: NSPoint = NSEvent.mouseLocation) {
        guard let startMouse = dragStartMouseLocation,
              let startOrigin = dragStartPanelOrigin,
              mouseLocation.x.isFinite,
              mouseLocation.y.isFinite else {
            return
        }
        let proposedOrigin = NSPoint(
            x: (startOrigin.x + (mouseLocation.x - startMouse.x)).rounded(),
            y: (startOrigin.y + (mouseLocation.y - startMouse.y)).rounded()
        )
        let targetScreen = screenContaining(point: mouseLocation) ?? panel.screen ?? activeScreen()
        let clampedOrigin = clampedOrigin(proposedOrigin, size: panel.frame.size, on: targetScreen)
        panel.setFrameOrigin(clampedOrigin)
    }

    /// Finishes the current drag and persists the pill's new position for subsequent dictations.
    func endDrag() {
        guard dragStartMouseLocation != nil else { return }
        dragStartMouseLocation = nil
        dragStartPanelOrigin = nil
        let targetScreen = panel.screen ?? activeScreen()
        let finalOrigin = clampedOrigin(panel.frame.origin, size: panel.frame.size, on: targetScreen)
        if finalOrigin != panel.frame.origin {
            panel.setFrameOrigin(finalOrigin)
        }
        persistCustomOrigin(finalOrigin)
    }

    /// Cancels an in-progress drag without changing the previously saved custom position.
    func cancelDrag() {
        dragStartMouseLocation = nil
        dragStartPanelOrigin = nil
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
        cancelDrag()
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
        let targetFrame = resolvedFrame(for: fittingSize, repositionToActiveScreen: repositionToActiveScreen)

        if panel.isVisible {
            applyFrame(targetFrame, animated: true)
        } else {
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()
        }
    }

    private func resizeCurrentPanelIfNeeded() {
        // Avoid fighting an active pointer drag if size subtly changes mid-drag.
        guard dragStartMouseLocation == nil else { return }
        let fittingSize = measuredFittingSize()
        let currentSize = panel.frame.size
        guard abs(fittingSize.width - currentSize.width) > 1.0 ||
                abs(fittingSize.height - currentSize.height) > 1.0 else {
            return
        }

        let targetFrame = resolvedFrame(for: fittingSize, repositionToActiveScreen: false)
        applyFrame(targetFrame, animated: false)
    }

    private func resolvedFrame(for size: NSSize, repositionToActiveScreen: Bool) -> NSRect {
        if hasCustomPosition || dragStartMouseLocation != nil {
            if repositionToActiveScreen, let savedOrigin = savedCustomOrigin {
                let savedCenter = NSPoint(
                    x: savedOrigin.x + (size.width / 2.0),
                    y: savedOrigin.y + (size.height / 2.0)
                )
                if let screen = screenContaining(point: savedCenter) {
                    let clamped = clampedOrigin(savedOrigin, size: size, on: screen)
                    return NSRect(origin: clamped, size: size)
                }
                // Saved custom origin lies on a disconnected display; fall back cleanly
                // to default bottom-center on the active screen without clobbering the saved spot.
                return centeredBottomFrame(for: size, on: activeScreen())
            } else {
                let currentFrame = panel.frame
                let anchoredOrigin = NSPoint(
                    x: (currentFrame.midX - (size.width / 2.0)).rounded(),
                    y: (currentFrame.midY - (size.height / 2.0)).rounded()
                )
                let screen = panel.screen ?? activeScreen()
                let clamped = clampedOrigin(anchoredOrigin, size: size, on: screen)
                return NSRect(origin: clamped, size: size)
            }
        }

        let screen = repositionToActiveScreen
            ? activeScreen()
            : (panel.screen ?? activeScreen())
        return centeredBottomFrame(for: size, on: screen)
    }

    private func persistCustomOrigin(_ origin: NSPoint) {
        guard origin.x.isFinite, origin.y.isFinite else { return }
        userDefaults.set(Double(origin.x), forKey: Self.customOriginXKey)
        userDefaults.set(Double(origin.y), forKey: Self.customOriginYKey)
    }

    private func clampedOrigin(_ origin: NSPoint, size: NSSize, on screen: NSScreen?) -> NSPoint {
        guard let visibleFrame = screen?.visibleFrame else {
            return origin
        }
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - size.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - size.height)
        return NSPoint(
            x: min(max(origin.x, visibleFrame.minX), maxX).rounded(),
            y: min(max(origin.y, visibleFrame.minY), maxY).rounded()
        )
    }

    private func screenContaining(point: NSPoint) -> NSScreen? {
        NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) })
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

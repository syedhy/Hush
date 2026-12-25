import AppKit
import SwiftUI

/// Non-activating borderless floating panel used to present the dictation HUD
/// across Spaces and full-screen apps without stealing keyboard focus.
@MainActor
final class FloatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect = NSRect(x: 0, y: 0, width: 410, height: 96)) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        configurePanel()
    }

    private func configurePanel() {
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        isMovable = true
        // SwiftUI's `DragGesture` (with `FloatingHUDHostingView.mouseDownCanMoveWindow = false`)
        // owns dragging so clicks on notice buttons are never hijacked by AppKit window movement.
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = false
    }
}

/// Hosting view configured so interactive SwiftUI controls and pill drag gestures
/// inside the non-activating HUD receive pointer events immediately without
/// activating Hush or letting AppKit hijack button clicks.
@MainActor
final class FloatingHUDHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

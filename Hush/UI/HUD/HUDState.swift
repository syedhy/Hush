import Foundation
import Observation

/// Visual severity for transient non-blocking HUD notices.
enum HUDNoticeStyle: Equatable, Sendable {
    case info
    case warning
    case error
}

/// Current presentation phase of the floating dictation HUD.
enum HUDPhase: Equatable, Sendable {
    case hidden
    case arming
    case listening(elapsedSeconds: TimeInterval, audioLevel: Float)
    case processing
    case success(message: String)
    case notice(title: String, detail: String?, style: HUDNoticeStyle, recoverableText: String?)

    var isVisible: Bool {
        self != .hidden
    }
}

/// Observable state and action callbacks backing `FloatingHUDView`.
@MainActor
@Observable
final class HUDViewModel {
    static let waveformSampleCount = 8

    var phase: HUDPhase
    var levelHistory: [Float]
    var liveTranscriptPreview: String = ""
    var onStopAndPaste: (() -> Void)?
    var onStopAndCopy: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCopyRecovery: ((String) -> Void)?
    var onDismiss: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragChanged: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var onDragCancelled: (() -> Void)?

    init(
        phase: HUDPhase = .hidden,
        levelHistory: [Float] = Array(repeating: 0, count: HUDViewModel.waveformSampleCount),
        liveTranscriptPreview: String = "",
        onStopAndPaste: (() -> Void)? = nil,
        onStopAndCopy: (() -> Void)? = nil,
        onCancel: (() -> Void)? = nil,
        onCopyRecovery: ((String) -> Void)? = nil,
        onDismiss: (() -> Void)? = nil,
        onDragBegan: (() -> Void)? = nil,
        onDragChanged: (() -> Void)? = nil,
        onDragEnded: (() -> Void)? = nil,
        onDragCancelled: (() -> Void)? = nil
    ) {
        self.phase = phase
        self.levelHistory = Self.normalizedHistory(levelHistory)
        self.liveTranscriptPreview = liveTranscriptPreview
        self.onStopAndPaste = onStopAndPaste
        self.onStopAndCopy = onStopAndCopy
        self.onCancel = onCancel
        self.onCopyRecovery = onCopyRecovery
        self.onDismiss = onDismiss
        self.onDragBegan = onDragBegan
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.onDragCancelled = onDragCancelled
    }

    func appendAudioLevel(_ level: Float) {
        let clamped = level.isFinite ? min(max(level, 0), 1) : 0
        if levelHistory.count != Self.waveformSampleCount {
            levelHistory = Self.normalizedHistory(levelHistory)
        }
        levelHistory.removeFirst()
        levelHistory.append(clamped)
    }

    func resetLevelHistory() {
        levelHistory = Array(repeating: 0, count: Self.waveformSampleCount)
    }

    private static func normalizedHistory(_ values: [Float]) -> [Float] {
        let count = waveformSampleCount
        if values.count == count {
            return values
        }
        if values.count > count {
            return Array(values.suffix(count))
        }
        return Array(repeating: 0, count: count - values.count) + values
    }
}

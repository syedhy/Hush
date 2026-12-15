import AppKit
import AVFoundation
import Foundation
import Observation

/// Microphone authorization state mapped from `AVCaptureDevice.authorizationStatus(for: .audio)`.
enum MicrophoneAuthorizationStatus: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted

    init(avStatus: AVAuthorizationStatus) {
        switch avStatus {
        case .notDetermined:
            self = .notDetermined
        case .authorized:
            self = .authorized
        case .denied:
            self = .denied
        case .restricted:
            self = .restricted
        @unknown default:
            self = .denied
        }
    }

    var isAuthorized: Bool {
        self == .authorized
    }
}

/// Manages macOS permission checks and deep-links without triggering premature OS prompts.
@MainActor
@Observable
final class PermissionsService {
    private(set) var microphoneStatus: MicrophoneAuthorizationStatus

    @ObservationIgnored
    private var activationObserverTask: Task<Void, Never>?

    var isMicrophoneAuthorized: Bool {
        microphoneStatus.isAuthorized
    }

    init(observeAppActivation: Bool = true) {
        self.microphoneStatus = MicrophoneAuthorizationStatus(
            avStatus: AVCaptureDevice.authorizationStatus(for: .audio)
        )

        if observeAppActivation {
            startObservingAppActivation()
        }
    }

    deinit {
        activationObserverTask?.cancel()
    }

    /// Refreshes the cached microphone authorization status from TCC.
    func refreshMicrophoneStatus() {
        microphoneStatus = MicrophoneAuthorizationStatus(
            avStatus: AVCaptureDevice.authorizationStatus(for: .audio)
        )
    }

    /// Requests microphone access if undetermined, or returns the current authorization state.
    func requestMicrophonePermission() async -> Bool {
        refreshMicrophoneStatus()

        switch microphoneStatus {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            refreshMicrophoneStatus()
            return granted
        }
    }

    /// Opens System Settings directly to Privacy & Security -> Microphone.
    func openMicrophoneSystemSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func startObservingAppActivation() {
        activationObserverTask = Task { [weak self] in
            let notifications = NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification
            )
            for await _ in notifications {
                guard !Task.isCancelled else { break }
                self?.refreshMicrophoneStatus()
            }
        }
    }
}

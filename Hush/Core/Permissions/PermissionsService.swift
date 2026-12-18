import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import Observation

/// Abstraction for querying and refreshing TCC permissions used by hotkey and audio services.
@MainActor
protocol PermissionProviding: AnyObject {
    var isMicrophoneAuthorized: Bool { get }
    var isAccessibilityTrusted: Bool { get }
    var hasInputMonitoringAccess: Bool { get }
    func refreshAllStatuses()
}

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
final class PermissionsService: PermissionProviding {
    private(set) var microphoneStatus: MicrophoneAuthorizationStatus
    private(set) var isAccessibilityTrusted: Bool
    private(set) var hasInputMonitoringAccess: Bool

    @ObservationIgnored
    private var activationObserverTask: Task<Void, Never>?

    var isMicrophoneAuthorized: Bool {
        microphoneStatus.isAuthorized
    }

    init(observeAppActivation: Bool = true) {
        self.microphoneStatus = MicrophoneAuthorizationStatus(
            avStatus: AVCaptureDevice.authorizationStatus(for: .audio)
        )
        self.isAccessibilityTrusted = Self.currentAccessibilityTrustStatus()
        self.hasInputMonitoringAccess = CGPreflightListenEventAccess()

        if observeAppActivation {
            startObservingAppActivation()
        }
    }

    deinit {
        activationObserverTask?.cancel()
    }

    /// Refreshes all cached TCC permission statuses (microphone, accessibility, and input monitoring).
    func refreshAllStatuses() {
        refreshMicrophoneStatus()
        refreshAccessibilityStatus()
        refreshInputMonitoringStatus()
    }

    /// Refreshes the cached microphone authorization status from TCC.
    func refreshMicrophoneStatus() {
        microphoneStatus = MicrophoneAuthorizationStatus(
            avStatus: AVCaptureDevice.authorizationStatus(for: .audio)
        )
    }

    /// Refreshes the cached Accessibility trust status from TCC without prompting.
    func refreshAccessibilityStatus() {
        isAccessibilityTrusted = Self.currentAccessibilityTrustStatus()
    }

    /// Refreshes the cached Input Monitoring status from TCC without prompting.
    func refreshInputMonitoringStatus() {
        hasInputMonitoringAccess = CGPreflightListenEventAccess()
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

    /// Prompts the user for Accessibility trust if not yet granted and returns the current trust status.
    @discardableResult
    func requestAccessibilityAccess() -> Bool {
        let promptKey = Self.accessibilityPromptOptionKey
        let options: NSMutableDictionary = [promptKey: kCFBooleanTrue as Any]
        if #available(macOS 27.3, *) {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = kAXTrustedCheckTargetAllApplications
        }
        let trusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
        isAccessibilityTrusted = trusted
        return trusted
    }

    /// Prompts the user for Input Monitoring access if not yet granted and returns the result.
    @discardableResult
    func requestInputMonitoringAccess() -> Bool {
        let granted = CGRequestListenEventAccess()
        refreshInputMonitoringStatus()
        return granted || hasInputMonitoringAccess
    }

    /// Opens System Settings directly to Privacy & Security -> Microphone.
    func openMicrophoneSystemSettings() {
        openPrivacySettingsPane("Privacy_Microphone")
    }

    /// Opens System Settings directly to Privacy & Security -> Accessibility.
    func openAccessibilitySettings() {
        openPrivacySettingsPane("Privacy_Accessibility")
    }

    /// Opens System Settings directly to Privacy & Security -> Input Monitoring.
    func openInputMonitoringSettings() {
        openPrivacySettingsPane("Privacy_ListenEvent")
    }

    /// Relaunches Hush so macOS applies newly granted Accessibility or Input Monitoring permissions.
    func relaunchApplication() {
        let bundleURL = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, error in
            guard error == nil else { return }
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private func openPrivacySettingsPane(_ pane: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private static func currentAccessibilityTrustStatus() -> Bool {
        if #available(macOS 27.3, *) {
            let options: NSDictionary = [
                kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications
            ]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        } else {
            return AXIsProcessTrusted()
        }
    }

    /// `kAXTrustedCheckOptionPrompt` is declared as a mutable global `CFStringRef` in HIServices;
    /// reading it via a single MainActor helper keeps Swift 6 strict concurrency satisfied.
    private static var accessibilityPromptOptionKey: String {
        "AXTrustedCheckOptionPrompt"
    }

    private func startObservingAppActivation() {
        activationObserverTask = Task { [weak self] in
            let notifications = NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification
            )
            for await _ in notifications {
                guard !Task.isCancelled else { break }
                self?.refreshAllStatuses()
            }
        }
    }
}

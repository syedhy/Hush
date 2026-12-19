import AppKit
import Foundation
import Observation
import ServiceManagement
import os

/// Normalized representation of `SMAppService.Status` for testability and UI display.
enum LoginItemStatus: Equatable, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound

    init(smStatus: SMAppService.Status) {
        switch smStatus {
        case .notRegistered:
            self = .notRegistered
        case .enabled:
            self = .enabled
        case .requiresApproval:
            self = .requiresApproval
        case .notFound:
            self = .notFound
        @unknown default:
            self = .notFound
        }
    }
}

/// Human-readable errors surfaced when updating Hush's Launch at Login registration.
enum LoginItemServiceError: LocalizedError, Equatable, Sendable {
    case registrationFailed(String)
    case unregistrationFailed(String)

    var errorDescription: String? {
        switch self {
        case .registrationFailed(let detail):
            return "Couldn't turn on Launch at Login. \(detail)"
        case .unregistrationFailed(let detail):
            return "Couldn't turn off Launch at Login. \(detail)"
        }
    }
}

/// Controlling interface for Launch at Login registration and first-launch prompt state.
@MainActor
protocol LoginItemControlling: AnyObject {
    var isEnabled: Bool { get }
    var needsApproval: Bool { get }
    var status: LoginItemStatus { get }
    var statusDescription: String { get }
    var shouldPromptOnFirstLaunch: Bool { get }
    func setEnabled(_ enabled: Bool) throws
    func refresh()
    func openLoginItemsSettings()
    func markPrompted()
}

/// Injectable backend wrapping `SMAppService.mainApp` so unit tests never mutate system state.
protocol LoginItemBackend: Sendable {
    func currentStatus() -> LoginItemStatus
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

/// Production backend backed by `SMAppService.mainApp`.
struct SystemLoginItemBackend: LoginItemBackend {
    func currentStatus() -> LoginItemStatus {
        LoginItemStatus(smStatus: SMAppService.mainApp.status)
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Manages Launch at Login using `SMAppService.mainApp` along with one-time prompt tracking.
@MainActor
@Observable
final class LoginItemService: LoginItemControlling {
    static let hasPromptedDefaultsKey = "hush.loginItem.hasPrompted"

    private(set) var status: LoginItemStatus = .notRegistered
    private(set) var hasPrompted: Bool = false

    @ObservationIgnored
    private let backend: any LoginItemBackend
    @ObservationIgnored
    private let userDefaults: UserDefaults
    @ObservationIgnored
    private let isRunningUnderTests: Bool
    @ObservationIgnored
    private let logger = Logger(subsystem: "com.hyder.Hush", category: "LoginItemService")

    var isEnabled: Bool {
        status == .enabled
    }

    var needsApproval: Bool {
        status == .requiresApproval
    }

    var statusDescription: String {
        switch status {
        case .enabled:
            return "Hush opens automatically when you log in."
        case .requiresApproval:
            return "Waiting for approval in System Settings → General → Login Items."
        case .notRegistered:
            return "Off — Hush will stay closed until you open it."
        case .notFound:
            return "Move Hush to your Applications folder to enable Launch at Login."
        }
    }

    var shouldPromptOnFirstLaunch: Bool {
        guard !isRunningUnderTests else { return false }
        guard !hasPrompted else { return false }
        return status != .enabled
    }

    init(
        backend: (any LoginItemBackend)? = nil,
        userDefaults: UserDefaults = .standard,
        isRunningUnderTests: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    ) {
        self.backend = backend ?? SystemLoginItemBackend()
        self.userDefaults = userDefaults
        self.isRunningUnderTests = isRunningUnderTests
        self.hasPrompted = userDefaults.bool(forKey: Self.hasPromptedDefaultsKey)
        self.status = self.backend.currentStatus()
    }

    func refresh() {
        status = backend.currentStatus()
        hasPrompted = userDefaults.bool(forKey: Self.hasPromptedDefaultsKey)
    }

    func setEnabled(_ enabled: Bool) throws {
        let current = backend.currentStatus()
        status = current

        do {
            if enabled {
                guard current != .enabled else { return }
                try backend.register()
            } else {
                guard current == .enabled || current == .requiresApproval else { return }
                try backend.unregister()
            }
            refresh()
        } catch {
            refresh()
            let detail = error.localizedDescription
            logger.error("Login item update failed (enabled=\(enabled)): \(detail, privacy: .public)")
            if enabled {
                throw LoginItemServiceError.registrationFailed(detail)
            } else {
                throw LoginItemServiceError.unregistrationFailed(detail)
            }
        }
    }

    func openLoginItemsSettings() {
        backend.openSystemSettings()
    }

    func markPrompted() {
        hasPrompted = true
        userDefaults.set(true, forKey: Self.hasPromptedDefaultsKey)
    }
}

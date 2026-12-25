import AppKit
import Foundation
import Observation
import os

/// Supported media sources Hush can safely auto-pause and resume via Automation scripts.
enum MediaPlaybackApp: String, CaseIterable, Equatable, Hashable, Sendable {
    case spotify = "com.spotify.client"
    case music = "com.apple.Music"
    case safari = "com.apple.Safari"
    case chrome = "com.google.Chrome"
    case arc = "company.thebrowser.Browser"
    case brave = "com.brave.Browser"
    case edge = "com.microsoft.edgemac"

    var bundleIdentifier: String { rawValue }

    var displayName: String {
        switch self {
        case .spotify: "Spotify"
        case .music: "Apple Music"
        case .safari: "Safari"
        case .chrome: "Google Chrome"
        case .arc: "Arc"
        case .brave: "Brave"
        case .edge: "Microsoft Edge"
        }
    }

    var isBrowser: Bool {
        switch self {
        case .spotify, .music:
            return false
        case .safari, .chrome, .arc, .brave, .edge:
            return true
        }
    }
}

/// Controlling interface for auto-pausing active media during dictation.
@MainActor
protocol MediaPlaybackControlling: AnyObject {
    var isEnabled: Bool { get set }
    var pausedApps: Set<MediaPlaybackApp> { get }
    func pauseIfPlaying() async
    func resumeIfPaused() async
}

/// Result of running a single AppleScript snippet with a strict timeout.
enum MediaScriptResult: Equatable, Sendable {
    case output(String)
    case timedOut
    case failed(String)
}

/// Auto-pauses currently playing media (Spotify, Apple Music, and supported browsers) when
/// dictation begins and resumes only the apps Hush paused when dictation ends.
///
/// Implementation notes:
/// - Only queries apps already present in `NSRunningApplication` so it never launches players.
/// - Executes `/usr/bin/osascript` off the main actor with a strict timeout so dictation start
///   is never stalled by an unresponsive app or pending Automation dialog.
/// - Does NOT use private APIs or blind global media-key events that could toggle the wrong app.
/// - Browser pause/resume relies on the user enabling "Allow JavaScript from Apple Events" in
///   the browser; if disabled, the error is caught silently and ignored.
@MainActor
@Observable
final class MediaPlaybackService: MediaPlaybackControlling {
    typealias RunningAppsProvider = @Sendable () -> Set<MediaPlaybackApp>
    typealias ScriptExecutor = @Sendable (_ script: String, _ timeout: Duration) async -> MediaScriptResult

    static let isEnabledDefaultsKey = "hush.mediaPlayback.autoPauseEnabled"
    nonisolated static let defaultPauseTimeout: Duration = .milliseconds(450)
    nonisolated static let defaultResumeTimeout: Duration = .milliseconds(500)

    var isEnabled: Bool {
        didSet {
            userDefaults?.set(isEnabled, forKey: Self.isEnabledDefaultsKey)
            if !isEnabled {
                pausedApps.removeAll()
            }
        }
    }

    private(set) var pausedApps: Set<MediaPlaybackApp> = []

    @ObservationIgnored
    private let runningAppsProvider: RunningAppsProvider
    @ObservationIgnored
    private let scriptExecutor: ScriptExecutor
    @ObservationIgnored
    private let pauseTimeout: Duration
    @ObservationIgnored
    private let resumeTimeout: Duration
    @ObservationIgnored
    private let userDefaults: UserDefaults?
    @ObservationIgnored
    private var sessionGeneration: UInt64 = 0
    @ObservationIgnored
    private var unavailableBrowsers: Set<MediaPlaybackApp> = []
    @ObservationIgnored
    private let logger = Logger(subsystem: "com.hyder.Hush", category: "MediaPlaybackService")

    init(
        isEnabled: Bool? = nil,
        userDefaults: UserDefaults? = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? .standard : nil,
        pauseTimeout: Duration = MediaPlaybackService.defaultPauseTimeout,
        resumeTimeout: Duration = MediaPlaybackService.defaultResumeTimeout,
        runningAppsProvider: (@Sendable () -> Set<MediaPlaybackApp>)? = nil,
        scriptExecutor: ScriptExecutor? = nil
    ) {
        self.userDefaults = userDefaults
        if let isEnabled {
            self.isEnabled = isEnabled
        } else if let userDefaults, userDefaults.object(forKey: Self.isEnabledDefaultsKey) != nil {
            self.isEnabled = userDefaults.bool(forKey: Self.isEnabledDefaultsKey)
        } else {
            self.isEnabled = true
        }
        self.pauseTimeout = pauseTimeout
        self.resumeTimeout = resumeTimeout
        self.runningAppsProvider = runningAppsProvider ?? Self.liveRunningMediaApps
        self.scriptExecutor = scriptExecutor ?? Self.runAppleScript
    }

    /// Queries currently running media apps concurrently and pauses any active playback.
    /// Completes within `pauseTimeout` so dictation startup is never blocked.
    func pauseIfPlaying() async {
        guard isEnabled else { return }

        sessionGeneration &+= 1
        let activeGeneration = sessionGeneration

        let runningApps = runningAppsProvider()
        let candidates = runningApps.filter { app in
            !(app.isBrowser && unavailableBrowsers.contains(app))
        }
        guard !candidates.isEmpty else { return }

        let timeout = pauseTimeout
        let executor = scriptExecutor

        let results = await withTaskGroup(of: (MediaPlaybackApp, MediaScriptResult).self) { group in
            for app in candidates {
                let script = Self.pauseScript(for: app)
                group.addTask {
                    let result = await executor(script, timeout)
                    return (app, result)
                }
            }

            var collected: [(MediaPlaybackApp, MediaScriptResult)] = []
            collected.reserveCapacity(candidates.count)
            for await entry in group {
                collected.append(entry)
            }
            return collected
        }

        var newlyPaused: Set<MediaPlaybackApp> = []
        for (app, result) in results {
            switch result {
            case .output(let text):
                if text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "paused" {
                    newlyPaused.insert(app)
                }
            case .timedOut:
                if app.isBrowser {
                    // Browser resume JS only plays elements explicitly tagged with `data-hush-paused`,
                    // so tracking timed-out browsers is safe and recovers if pause landed right before SIGTERM.
                    newlyPaused.insert(app)
                }
                logger.debug("Pause query timed out for \(app.displayName, privacy: .public)")
            case .failed(let message):
                if app.isBrowser && Self.isJavaScriptAppleEventsDisabled(message) {
                    unavailableBrowsers.insert(app)
                    logger.info("Skipping \(app.displayName, privacy: .public): JavaScript from Apple Events is disabled.")
                } else {
                    logger.debug("Pause query skipped for \(app.displayName, privacy: .public): \(message, privacy: .public)")
                }
            }
        }

        guard sessionGeneration == activeGeneration else {
            // Dictation already ended before the pause query returned — immediately undo anything we paused.
            if !newlyPaused.isEmpty {
                await resume(apps: newlyPaused)
            }
            return
        }

        pausedApps.formUnion(newlyPaused)
    }

    /// Resumes only the apps that Hush previously paused during the active dictation session.
    func resumeIfPaused() async {
        sessionGeneration &+= 1
        let appsToResume = pausedApps
        pausedApps.removeAll()

        guard !appsToResume.isEmpty else { return }
        await resume(apps: appsToResume)
    }

    /// Clears cached browser capability failures (for example, after the user changes browser settings).
    func resetBrowserAvailabilityCache() {
        unavailableBrowsers.removeAll()
    }

    // MARK: - Private Helpers

    private func resume(apps: Set<MediaPlaybackApp>) async {
        let timeout = resumeTimeout
        let executor = scriptExecutor
        let runningNow = runningAppsProvider()
        let stillRunning = apps.intersection(runningNow)
        guard !stillRunning.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            for app in stillRunning {
                let script = Self.resumeScript(for: app)
                group.addTask {
                    _ = await executor(script, timeout)
                }
            }
        }
    }

    // MARK: - Script Builders & Pure Helpers

    nonisolated static func liveRunningMediaApps() -> Set<MediaPlaybackApp> {
        var running: Set<MediaPlaybackApp> = []
        for app in MediaPlaybackApp.allCases {
            if !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleIdentifier).isEmpty {
                running.insert(app)
            }
        }
        return running
    }

    nonisolated static func pauseScript(for app: MediaPlaybackApp) -> String {
        switch app {
        case .spotify, .music:
            return """
            tell application id "\(app.bundleIdentifier)"
                if player state is playing then
                    pause
                    return "paused"
                end if
                return "idle"
            end tell
            """
        case .safari:
            return """
            tell application id "\(app.bundleIdentifier)"
                set pausedAny to false
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            set r to do JavaScript "\(safariPauseJS)" in t
                            if r is "1" then set pausedAny to true
                        end try
                    end repeat
                end repeat
                if pausedAny then return "paused"
                return "idle"
            end tell
            """
        case .chrome, .arc, .brave, .edge:
            return """
            tell application id "\(app.bundleIdentifier)"
                set pausedAny to false
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            set r to execute t javascript "\(chromiumPauseJS)"
                            if r is "1" then set pausedAny to true
                        end try
                    end repeat
                end repeat
                if pausedAny then return "paused"
                return "idle"
            end tell
            """
        }
    }

    nonisolated static func resumeScript(for app: MediaPlaybackApp) -> String {
        switch app {
        case .spotify, .music:
            return """
            tell application id "\(app.bundleIdentifier)"
                if player state is paused then
                    play
                    return "resumed"
                end if
                return "idle"
            end tell
            """
        case .safari:
            return """
            tell application id "\(app.bundleIdentifier)"
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            do JavaScript "\(browserResumeJS)" in t
                        end try
                    end repeat
                end repeat
                return "resumed"
            end tell
            """
        case .chrome, .arc, .brave, .edge:
            return """
            tell application id "\(app.bundleIdentifier)"
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            execute t javascript "\(browserResumeJS)"
                        end try
                    end repeat
                end repeat
                return "resumed"
            end tell
            """
        }
    }

    nonisolated static func isJavaScriptAppleEventsDisabled(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("javascript through applescript is turned off")
            || lower.contains("allow javascript from apple events")
    }

    nonisolated private static let pauseJSBody =
        "(() => { const els = Array.from(document.querySelectorAll('video, audio')).filter(e => !e.paused && !e.ended && e.readyState > 2); if (els.length === 0) return '0'; els.forEach(e => { e.dataset.hushPaused = '1'; e.pause(); }); return '1'; })()"

    nonisolated private static let safariPauseJS = pauseJSBody
    nonisolated private static let chromiumPauseJS = pauseJSBody

    nonisolated private static let browserResumeJS =
        "(() => { const els = Array.from(document.querySelectorAll('video[data-hush-paused], audio[data-hush-paused]')); els.forEach(e => { delete e.dataset.hushPaused; if (e.paused && !e.ended) { const p = e.play(); if (p && p.catch) p.catch(() => {}); } }); return els.length > 0 ? '1' : '0'; })()"

    private final class ScriptProcessContext: @unchecked Sendable {
        let process: Process
        let stdoutPipe: Pipe
        let stderrPipe: Pipe

        init(process: Process, stdoutPipe: Pipe, stderrPipe: Pipe) {
            self.process = process
            self.stdoutPipe = stdoutPipe
            self.stderrPipe = stderrPipe
        }
    }

    /// Executes `/usr/bin/osascript -e <script>` asynchronously with a strict timeout and task cancellation support.
    nonisolated static func runAppleScript(_ script: String, timeout: Duration) async -> MediaScriptResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let context = ScriptProcessContext(
            process: process,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                struct ScriptRunState: Sendable {
                    var didResume: Bool = false
                    var timeoutTask: Task<Void, Never>? = nil
                }
                let runState = OSAllocatedUnfairLock(initialState: ScriptRunState())

                @Sendable func finish(_ result: MediaScriptResult) {
                    let (shouldResume, pendingTask) = runState.withLock { state -> (Bool, Task<Void, Never>?) in
                        let task = state.timeoutTask
                        state.timeoutTask = nil
                        if state.didResume {
                            return (false, task)
                        }
                        state.didResume = true
                        return (true, task)
                    }
                    pendingTask?.cancel()
                    if shouldResume {
                        continuation.resume(returning: result)
                    }
                }

                process.terminationHandler = { terminated in
                    if terminated.terminationStatus == 0 {
                        let data = context.stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        let output = String(data: data, encoding: .utf8) ?? ""
                        finish(.output(output))
                    } else {
                        let data = context.stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        let errorText = String(data: data, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(terminated.terminationStatus)"
                        finish(.failed(errorText))
                    }
                }

                if Task.isCancelled {
                    finish(.timedOut)
                    return
                }

                do {
                    try process.run()
                } catch {
                    finish(.failed(error.localizedDescription))
                    return
                }

                let timeoutTask = Task.detached(priority: .userInitiated) {
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    if context.process.isRunning {
                        context.process.terminate()
                    }
                    finish(.timedOut)
                }

                let cancelImmediately = runState.withLock { state -> Bool in
                    if state.didResume {
                        return true
                    }
                    state.timeoutTask = timeoutTask
                    return false
                }
                if cancelImmediately {
                    timeoutTask.cancel()
                }
            }
        } onCancel: {
            if context.process.isRunning {
                context.process.terminate()
            }
        }
    }
}

import Foundation
import Observation

/// Navigation destinations in the Hush main window sidebar.
enum NavigationSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case overview
    case diagnostics
    case history
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview:
            return "Overview"
        case .diagnostics:
            return "Speech Diagnostics"
        case .history:
            return "Recent Dictations"
        case .settings:
            return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .overview:
            return "waveform.circle"
        case .diagnostics:
            return "waveform.and.mic"
        case .history:
            return "clock.arrow.circlepath"
        case .settings:
            return "gearshape"
        }
    }
}

/// High-level application lifecycle status for the Phase 1 shell.
enum AppStatus: Equatable, Sendable {
    case ready
    case backgroundActive
    case terminating

    var label: String {
        switch self {
        case .ready:
            return "Ready"
        case .backgroundActive:
            return "Running in Background"
        case .terminating:
            return "Quitting…"
        }
    }

    var detail: String {
        switch self {
        case .ready:
            return "Application shell active. Local speech and hotkey services will connect in upcoming phases."
        case .backgroundActive:
            return "Main window closed. Hush remains active in the menu bar."
        case .terminating:
            return "Cleaning up application resources."
        }
    }
}

/// Protocol for app-level services that must be stopped cleanly on quit.
@MainActor
protocol AppResource: AnyObject {
    func stopAndCleanUp()
}

/// Shared observable state for the Hush application shell.
@MainActor
@Observable
final class AppState {
    var selectedSection: NavigationSection = .overview
    var isMainWindowOpen: Bool = true
    private(set) var isTerminating: Bool = false
    private(set) var registeredResources: [any AppResource] = []

    let permissionsService: PermissionsService
    let audioCaptureService: AudioCaptureService
    let modelManager: ModelManager
    let speechEngine: any SpeechEngine

    private(set) var speechEngineState: SpeechEngineState = .unloaded

    init(
        permissionsService: PermissionsService = PermissionsService(),
        audioCaptureService: AudioCaptureService = AudioCaptureService(),
        modelManager: ModelManager = ModelManager(),
        speechEngine: any SpeechEngine = FluidAudioSpeechEngine()
    ) {
        self.permissionsService = permissionsService
        self.audioCaptureService = audioCaptureService
        self.modelManager = modelManager
        self.speechEngine = speechEngine
    }

    var status: AppStatus {
        if isTerminating {
            return .terminating
        }
        return isMainWindowOpen ? .ready : .backgroundActive
    }

    func refreshSpeechEngineState() async {
        speechEngineState = await speechEngine.state
    }

    func loadSpeechModels() async throws {
        guard case let .ready(asrDirectory, vadModelDirectory) = modelManager.state else {
            throw SpeechEngineError.modelFilesMissing("Models are not downloaded and verified.")
        }
        speechEngineState = .loading
        do {
            try await speechEngine.loadModels(asrDirectory: asrDirectory, vadModelDirectory: vadModelDirectory)
            speechEngineState = await speechEngine.state
        } catch {
            speechEngineState = await speechEngine.state
            throw error
        }
    }

    /// Automatically loads verified local models into memory when the engine is still unloaded.
    func loadSpeechModelsIfReady() async {
        await refreshSpeechEngineState()
        guard case .unloaded = speechEngineState,
              case .ready = modelManager.state else {
            return
        }
        try? await loadSpeechModels()
    }

    func unloadSpeechModels() async {
        await speechEngine.unload()
        speechEngineState = await speechEngine.state
    }

    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResult {
        speechEngineState = .transcribing
        do {
            let result = try await speechEngine.transcribe(request)
            speechEngineState = await speechEngine.state
            return result
        } catch {
            speechEngineState = await speechEngine.state
            throw error
        }
    }

    func registerResource(_ resource: any AppResource) {
        guard !registeredResources.contains(where: { $0 === resource }) else {
            return
        }
        registeredResources.append(resource)
    }

    func tearDownResources() {
        guard !isTerminating else { return }
        isTerminating = true
        for resource in registeredResources.reversed() {
            resource.stopAndCleanUp()
        }
        registeredResources.removeAll()
    }
}

import AppKit
import Foundation
import Observation

/// Navigation destinations in the Hush main window sidebar.
enum NavigationSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case overview
    case history
    case diagnostics
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview:
            return "Home"
        case .history:
            return "Recent"
        case .diagnostics:
            return "Test Mic"
        case .settings:
            return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .overview:
            return "house"
        case .history:
            return "clock.arrow.circlepath"
        case .diagnostics:
            return "mic"
        case .settings:
            return "gearshape"
        }
    }
}

/// High-level application lifecycle status.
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
            return "Click-to-speak dictation ready on-device. Press ⌥Space anywhere to start or stop."
        case .backgroundActive:
            return "Main window closed. Hush remains active in the menu bar for global dictation."
        case .terminating:
            return "Stopping dictation services and cleaning up application resources."
        }
    }
}

/// Protocol for app-level services that must be stopped cleanly on quit.
@MainActor
protocol AppResource: AnyObject {
    func stopAndCleanUp()
}

/// Shared observable state for the Hush application shell and dictation pipeline.
@MainActor
@Observable
final class AppState {
    private static let cleanupEnabledDefaultsKey = "hush.textCleanup.isEnabled"
    private static let contextualAIEnabledDefaultsKey = "hush.textCleanup.contextualAIEnabled"
    private static let removeFillerWordsDefaultsKey = "hush.textCleanup.removeFillerWords"
    private static let soundEffectsEnabledDefaultsKey = "hush.soundEffects.isEnabled"
    private static let selectedInputDeviceUIDDefaultsKey = "hush.audio.selectedInputDeviceUID"
    static let maxRecentDictations = 50

    var selectedSection: NavigationSection = .overview
    var isMainWindowOpen: Bool = true
    private(set) var isTerminating: Bool = false
    private(set) var registeredResources: [any AppResource] = []

    var isCleanupEnabled: Bool {
        didSet {
            userDefaults.set(isCleanupEnabled, forKey: Self.cleanupEnabledDefaultsKey)
        }
    }

    var isContextualAIEnabled: Bool {
        didSet {
            userDefaults.set(isContextualAIEnabled, forKey: Self.contextualAIEnabledDefaultsKey)
        }
    }

    var isContextualAIAvailable: Bool {
        ContextualAITextProcessor.isSystemModelAvailable
    }

    var removeFillerWords: Bool {
        didSet {
            userDefaults.set(removeFillerWords, forKey: Self.removeFillerWordsDefaultsKey)
        }
    }

    var isSoundEffectsEnabled: Bool {
        didSet {
            userDefaults.set(isSoundEffectsEnabled, forKey: Self.soundEffectsEnabledDefaultsKey)
        }
    }

    var selectedInputDeviceUID: String? {
        didSet {
            if let selectedInputDeviceUID, !selectedInputDeviceUID.isEmpty {
                userDefaults.set(selectedInputDeviceUID, forKey: Self.selectedInputDeviceUIDDefaultsKey)
            } else {
                userDefaults.removeObject(forKey: Self.selectedInputDeviceUIDDefaultsKey)
            }
            audioCaptureService.selectedInputDeviceUID = selectedInputDeviceUID
        }
    }

    var lastDictation: LastDictationRecord?
    var recentDictations: [LastDictationRecord] = []

    var liveTranscriptPreview: String {
        hudController.viewModel.liveTranscriptPreview
    }

    let permissionsService: PermissionsService
    let audioCaptureService: AudioCaptureService
    let modelManager: ModelManager
    let speechEngine: any SpeechEngine
    let hotkeyService: any HotkeyControlling
    let textProcessor: any TextProcessingEngine
    let textInsertionService: any TextInserting
    let hudController: FloatingHUDController
    let soundFeedback: any SoundFeedbackProviding
    let dictationCoordinator: DictationCoordinator

    private(set) var speechEngineState: SpeechEngineState = .unloaded

    @ObservationIgnored
    private let userDefaults: UserDefaults

    init(
        permissionsService: PermissionsService? = nil,
        audioCaptureService: AudioCaptureService? = nil,
        modelManager: ModelManager? = nil,
        speechEngine: any SpeechEngine = FluidAudioSpeechEngine(),
        hotkeyService: (any HotkeyControlling)? = nil,
        textProcessor: any TextProcessingEngine = ContextualAITextProcessor(),
        textInsertionService: (any TextInserting)? = nil,
        hudController: FloatingHUDController? = nil,
        soundFeedback: (any SoundFeedbackProviding)? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        let resolvedPermissions = permissionsService ?? PermissionsService()
        let resolvedAudioCapture = audioCaptureService ?? AudioCaptureService()
        let resolvedModelManager = modelManager ?? ModelManager()
        let resolvedHotkeyService = hotkeyService ?? HotkeyService(permissionsService: resolvedPermissions)
        let resolvedTextInsertion = textInsertionService ?? TextInsertionService()
        let resolvedHUDController = hudController ?? FloatingHUDController()
        let resolvedSoundFeedback = soundFeedback ?? SoundFeedbackService()

        self.userDefaults = userDefaults
        self.isCleanupEnabled = userDefaults.object(forKey: Self.cleanupEnabledDefaultsKey) as? Bool ?? true
        self.isContextualAIEnabled = userDefaults.object(forKey: Self.contextualAIEnabledDefaultsKey) as? Bool ?? true
        self.removeFillerWords = userDefaults.object(forKey: Self.removeFillerWordsDefaultsKey) as? Bool ?? true
        self.isSoundEffectsEnabled = userDefaults.object(forKey: Self.soundEffectsEnabledDefaultsKey) as? Bool ?? true
        let savedInputDeviceUID = userDefaults.string(forKey: Self.selectedInputDeviceUIDDefaultsKey)
        let normalizedInputDeviceUID = (savedInputDeviceUID?.isEmpty == false) ? savedInputDeviceUID : nil
        self.selectedInputDeviceUID = normalizedInputDeviceUID
        resolvedAudioCapture.selectedInputDeviceUID = normalizedInputDeviceUID

        self.permissionsService = resolvedPermissions
        self.audioCaptureService = resolvedAudioCapture
        self.modelManager = resolvedModelManager
        self.speechEngine = speechEngine
        self.hotkeyService = resolvedHotkeyService
        self.textProcessor = textProcessor
        self.textInsertionService = resolvedTextInsertion
        self.hudController = resolvedHUDController
        self.soundFeedback = resolvedSoundFeedback

        weak var weakSelf: AppState?
        self.dictationCoordinator = DictationCoordinator(
            hotkeyService: resolvedHotkeyService,
            audioCaptureService: resolvedAudioCapture,
            speechEngine: speechEngine,
            textProcessingEngine: textProcessor,
            textInsertionService: resolvedTextInsertion,
            permissionsService: resolvedPermissions,
            modelManager: resolvedModelManager,
            hudController: resolvedHUDController,
            soundFeedback: resolvedSoundFeedback,
            isSoundEffectsEnabled: {
                weakSelf?.isSoundEffectsEnabled ?? true
            },
            textProcessingOptions: {
                weakSelf?.textProcessingOptions ?? .default
            },
            onSpeechEngineStateChange: { newState in
                weakSelf?.speechEngineState = newState
            },
            onRecordCompleted: { record in
                weakSelf?.recordCompleted(record)
            },
            onCopyRecoveryText: { text in
                weakSelf?.copyTextToClipboard(text)
            }
        )
        weakSelf = self
    }

    func recordCompleted(_ record: LastDictationRecord) {
        lastDictation = record
        recentDictations.insert(record, at: 0)
        if recentDictations.count > Self.maxRecentDictations {
            recentDictations.removeLast(recentDictations.count - Self.maxRecentDictations)
        }
    }

    func clearRecentDictations() {
        recentDictations.removeAll()
    }

    var textProcessingOptions: TextProcessingOptions {
        TextProcessingOptions(
            isEnabled: isCleanupEnabled,
            removeFillers: removeFillerWords,
            normalizePunctuation: isCleanupEnabled,
            capitalizeSentences: isCleanupEnabled,
            useContextualAI: isContextualAIEnabled
        )
    }

    /// Toggles dictation from the UI (starts listening when idle, stops & pastes when listening).
    func toggleDictation() {
        dictationCoordinator.toggleDictation()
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

    /// Refreshes TCC statuses and updates or creates the global hotkey event tap if authorized.
    func refreshPermissionsAndHotkey() {
        permissionsService.refreshAllStatuses()
        hotkeyService.refreshPermissionsAndTap()
    }

    /// Copies the most recent dictation's final text to the system pasteboard.
    @discardableResult
    func copyLastDictationToClipboard() -> Bool {
        guard let text = lastDictation?.finalText, !text.isEmpty else {
            return false
        }
        return copyTextToClipboard(text)
    }

    /// Writes plain text persistently to `NSPasteboard.general`.
    @discardableResult
    func copyTextToClipboard(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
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

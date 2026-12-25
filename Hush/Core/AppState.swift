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
            return "Audio & Models"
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
            return "waveform"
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
            return "Click-to-speak dictation ready on-device. Press your shortcut anywhere to start or stop."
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
    private static let voiceCommandsEnabledDefaultsKey = "hush.textCleanup.voiceCommandsEnabled"
    private static let liveTypingEnabledDefaultsKey = "hush.dictation.isLiveTypingEnabled"
    private static let soundEffectsEnabledDefaultsKey = "hush.soundEffects.isEnabled"
    private static let selectedInputDeviceUIDDefaultsKey = "hush.audio.selectedInputDeviceUID"
    private static let keepRunningInMenuBarDefaultsKey = "hush.lifecycle.keepRunningInMenuBar"
    private static let modelUnloadTimeoutDefaultsKey = "hush.models.unloadTimeout"
    private static let recordingRetentionDefaultsKey = "hush.history.recordingRetention"
    private static let appendTrailingSpaceDefaultsKey = "hush.textCleanup.appendTrailingSpace"
    private static let shortcutActivationDefaultsKey = "hush.hotkey.activationMode"
    private static let onboardingCompletedDefaultsKey = "hush.onboarding.completed"
    private static let onboardingStepDefaultsKey = "hush.onboarding.step"
    static let maxRecentDictations = 50

    var selectedSection: NavigationSection = .overview
    var isMainWindowOpen: Bool = true
    private(set) var isTerminating: Bool = false
    private(set) var registeredResources: [any AppResource] = []

    // MARK: - Lifecycle & System Preferences

    var keepRunningInMenuBar: Bool {
        didSet {
            userDefaults.set(keepRunningInMenuBar, forKey: Self.keepRunningInMenuBarDefaultsKey)
        }
    }

    var loginItemError: String?

    var openAtLogin: Bool {
        loginItemService.isEnabled
    }

    var loginItemStatusDescription: String {
        loginItemService.statusDescription
    }

    var loginItemNeedsApproval: Bool {
        loginItemService.needsApproval
    }

    var shouldPromptOpenAtLogin: Bool {
        loginItemService.shouldPromptOnFirstLaunch
    }

    var autoPauseMedia: Bool {
        didSet {
            mediaPlaybackService.isEnabled = autoPauseMedia
            userDefaults.set(autoPauseMedia, forKey: MediaPlaybackService.isEnabledDefaultsKey)
        }
    }

    // MARK: - Cleanup, Voice Commands & Audio Preferences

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

    var voiceCommandsEnabled: Bool {
        didSet {
            userDefaults.set(voiceCommandsEnabled, forKey: Self.voiceCommandsEnabledDefaultsKey)
        }
    }

    var isLiveTypingEnabled: Bool {
        didSet {
            userDefaults.set(isLiveTypingEnabled, forKey: Self.liveTypingEnabledDefaultsKey)
        }
    }

    var isSoundEffectsEnabled: Bool {
        didSet {
            userDefaults.set(isSoundEffectsEnabled, forKey: Self.soundEffectsEnabledDefaultsKey)
        }
    }

    var appendTrailingSpace: Bool {
        didSet {
            userDefaults.set(appendTrailingSpace, forKey: Self.appendTrailingSpaceDefaultsKey)
        }
    }

    var modelUnloadTimeout: ModelUnloadTimeout {
        didSet {
            userDefaults.set(modelUnloadTimeout.rawValue, forKey: Self.modelUnloadTimeoutDefaultsKey)
            touchModelActivity()
        }
    }

    var recordingRetentionPeriod: RecordingRetentionPeriod {
        didSet {
            userDefaults.set(recordingRetentionPeriod.rawValue, forKey: Self.recordingRetentionDefaultsKey)
            pruneExpiredRecordings()
        }
    }

    var shortcutActivationMode: ShortcutActivationPreference {
        didSet {
            userDefaults.set(shortcutActivationMode.rawValue, forKey: Self.shortcutActivationDefaultsKey)
            hotkeyService.triggerMode = shortcutActivationMode.triggerMode
        }
    }

    var hasCompletedOnboarding: Bool {
        didSet {
            userDefaults.set(hasCompletedOnboarding, forKey: Self.onboardingCompletedDefaultsKey)
        }
    }

    var onboardingStepIndex: Int {
        didSet {
            userDefaults.set(onboardingStepIndex, forKey: Self.onboardingStepDefaultsKey)
        }
    }

    var isShowingOnboarding: Bool = false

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

    // MARK: - Shortcuts

    private(set) var primaryHotkeyBinding: HotkeyBinding
    var hotkeyValidationMessage: String?

    // MARK: - Vocabulary & Snippets

    private(set) var vocabularyEntries: [VocabularyEntry] = []

    // MARK: - History & Weekly Stats

    var lastDictation: LastDictationRecord?
    var recentDictations: [LastDictationRecord] = []
    private(set) var weeklyStats: WeeklyDictationStats

    // MARK: - Multi-Model Selection & Switching

    var modelActionError: String?
    private(set) var isSwitchingModel: Bool = false

    var availableModels: [ASRModelChoice] {
        modelManager.catalog
    }

    var selectedModelID: String {
        modelManager.selectedModelID
    }

    var installedModelIDs: Set<String> {
        modelManager.installedModelIDs
    }

    var downloadingModelID: String? {
        modelManager.downloadingModelID
    }

    var modelDownloadProgress: [String: Double] {
        modelManager.modelDownloadProgress
    }

    // MARK: - Audio File Transcription

    private(set) var isTranscribingFile: Bool = false
    private(set) var fileTranscriptionProgress: Double = 0
    private(set) var fileTranscriptionResult: AudioFileTranscriptionResult?
    var fileTranscriptionError: String?
    var isAudioDropTargeted: Bool = false

    var liveTranscriptPreview: String {
        hudController.viewModel.liveTranscriptPreview
    }

    // MARK: - Services

    let permissionsService: PermissionsService
    let audioCaptureService: AudioCaptureService
    let modelManager: ModelManager
    let speechEngine: any SpeechEngine
    let hotkeyService: any HotkeyControlling
    let textProcessor: any TextProcessingEngine
    let textInsertionService: any TextInserting
    let hudController: FloatingHUDController
    let soundFeedback: any SoundFeedbackProviding
    let historyStore: HistoryStore
    let vocabularyStore: VocabularyStore
    let loginItemService: LoginItemService
    let mediaPlaybackService: MediaPlaybackService
    let dictationCoordinator: DictationCoordinator

    private(set) var speechEngineState: SpeechEngineState = .unloaded

    @ObservationIgnored
    private let userDefaults: UserDefaults
    @ObservationIgnored
    private var fileTranscriptionTask: Task<Void, Never>?
    @ObservationIgnored
    private var fileTranscriptionTaskID: UUID?
    @ObservationIgnored
    private var idleUnloadWatcherTask: Task<Void, Never>?
    @ObservationIgnored
    private var lastModelActivityDate: Date = Date()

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
        historyStore: HistoryStore? = nil,
        vocabularyStore: VocabularyStore? = nil,
        loginItemService: LoginItemService? = nil,
        mediaPlaybackService: MediaPlaybackService? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        let resolvedPermissions = permissionsService ?? PermissionsService()
        let resolvedAudioCapture = audioCaptureService ?? AudioCaptureService()
        let resolvedModelManager = modelManager ?? ModelManager(userDefaults: userDefaults)
        let resolvedHotkeyService = hotkeyService ?? HotkeyService(
            permissionsService: resolvedPermissions,
            userDefaults: userDefaults
        )
        let resolvedTextInsertion = textInsertionService ?? TextInsertionService()
        let resolvedHUDController = hudController ?? FloatingHUDController()
        let resolvedSoundFeedback = soundFeedback ?? SoundFeedbackService()
        let resolvedHistoryStore = historyStore ?? HistoryStore(maxEntries: Self.maxRecentDictations)
        let resolvedVocabularyStore = vocabularyStore ?? VocabularyStore()
        let resolvedLoginItemService = loginItemService ?? LoginItemService(userDefaults: userDefaults)

        let savedAutoPause: Bool = if let mediaPlaybackService {
            mediaPlaybackService.isEnabled
        } else if userDefaults.object(forKey: MediaPlaybackService.isEnabledDefaultsKey) != nil {
            userDefaults.bool(forKey: MediaPlaybackService.isEnabledDefaultsKey)
        } else {
            false
        }
        let resolvedMediaPlaybackService = mediaPlaybackService ?? MediaPlaybackService(
            isEnabled: savedAutoPause,
            userDefaults: userDefaults
        )
        resolvedMediaPlaybackService.isEnabled = savedAutoPause

        self.userDefaults = userDefaults
        self.keepRunningInMenuBar = userDefaults.object(forKey: Self.keepRunningInMenuBarDefaultsKey) as? Bool ?? true
        self.autoPauseMedia = savedAutoPause
        self.isCleanupEnabled = userDefaults.object(forKey: Self.cleanupEnabledDefaultsKey) as? Bool ?? true
        self.isContextualAIEnabled = userDefaults.object(forKey: Self.contextualAIEnabledDefaultsKey) as? Bool ?? true
        self.removeFillerWords = userDefaults.object(forKey: Self.removeFillerWordsDefaultsKey) as? Bool ?? true
        self.voiceCommandsEnabled = userDefaults.object(forKey: Self.voiceCommandsEnabledDefaultsKey) as? Bool ?? true
        self.isLiveTypingEnabled = userDefaults.object(forKey: Self.liveTypingEnabledDefaultsKey) as? Bool ?? false
        self.isSoundEffectsEnabled = userDefaults.object(forKey: Self.soundEffectsEnabledDefaultsKey) as? Bool ?? true
        self.appendTrailingSpace = userDefaults.object(forKey: Self.appendTrailingSpaceDefaultsKey) as? Bool ?? false
        let savedUnloadRaw = userDefaults.string(forKey: Self.modelUnloadTimeoutDefaultsKey) ?? ""
        self.modelUnloadTimeout = ModelUnloadTimeout(rawValue: savedUnloadRaw) ?? .defaultValue
        let savedRetentionRaw = userDefaults.string(forKey: Self.recordingRetentionDefaultsKey) ?? ""
        self.recordingRetentionPeriod = RecordingRetentionPeriod(rawValue: savedRetentionRaw) ?? .defaultValue
        let savedActivationRaw = userDefaults.string(forKey: Self.shortcutActivationDefaultsKey) ?? ""
        let resolvedActivation = ShortcutActivationPreference(rawValue: savedActivationRaw) ?? .toggle
        self.shortcutActivationMode = resolvedActivation
        resolvedHotkeyService.triggerMode = resolvedActivation.triggerMode
        let completedOnboarding = userDefaults.object(forKey: Self.onboardingCompletedDefaultsKey) as? Bool ?? false
        self.hasCompletedOnboarding = completedOnboarding
        self.onboardingStepIndex = userDefaults.integer(forKey: Self.onboardingStepDefaultsKey)

        let savedInputDeviceUID = userDefaults.string(forKey: Self.selectedInputDeviceUIDDefaultsKey)
        let normalizedInputDeviceUID = (savedInputDeviceUID?.isEmpty == false) ? savedInputDeviceUID : nil
        self.selectedInputDeviceUID = normalizedInputDeviceUID
        resolvedAudioCapture.selectedInputDeviceUID = normalizedInputDeviceUID

        self.primaryHotkeyBinding = resolvedHotkeyService.binding ?? .defaultPrimary

        self.permissionsService = resolvedPermissions
        self.audioCaptureService = resolvedAudioCapture
        self.modelManager = resolvedModelManager
        self.speechEngine = speechEngine
        self.hotkeyService = resolvedHotkeyService
        self.textProcessor = textProcessor
        self.textInsertionService = resolvedTextInsertion
        self.hudController = resolvedHUDController
        self.soundFeedback = resolvedSoundFeedback
        self.historyStore = resolvedHistoryStore
        self.vocabularyStore = resolvedVocabularyStore
        self.loginItemService = resolvedLoginItemService
        self.mediaPlaybackService = resolvedMediaPlaybackService

        let loadedHistory = resolvedHistoryStore.load()
        self.recentDictations = loadedHistory
        self.lastDictation = loadedHistory.first
        self.weeklyStats = resolvedHistoryStore.currentWeeklyStats()
        self.vocabularyEntries = resolvedVocabularyStore.load()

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
            mediaPlaybackService: resolvedMediaPlaybackService,
            isSoundEffectsEnabled: {
                weakSelf?.isSoundEffectsEnabled ?? true
            },
            textProcessingOptions: {
                weakSelf?.textProcessingOptions ?? .default
            },
            vocabularyEntries: {
                weakSelf?.vocabularyEntries ?? []
            },
            voiceCommandsEnabled: {
                weakSelf?.voiceCommandsEnabled ?? true
            },
            isLiveTypingEnabled: {
                weakSelf?.isLiveTypingEnabled ?? false
            },
            onSpeechEngineStateChange: { newState in
                weakSelf?.speechEngineState = newState
            },
            onRecordCompleted: { record in
                weakSelf?.recordCompleted(record)
            },
            onSaveAudioRecordingAsync: { recordID, samples, sampleRate, timestamp in
                weakSelf?.saveRecordingAsync(
                    forRecordID: recordID,
                    samples: samples,
                    sampleRate: sampleRate,
                    timestamp: timestamp
                )
            },
            onTurnFinished: {
                weakSelf?.handleDictationTurnFinished()
            },
            onCopyRecoveryText: { text in
                weakSelf?.copyTextToClipboard(text)
            }
        )
        weakSelf = self
        self.isShowingOnboarding = !completedOnboarding && loadedHistory.isEmpty && !resolvedModelManager.checkLocalAvailability()
        self.startIdleUnloadWatcher()
    }

    // MARK: - Smart Idle Model Unloading

    func touchModelActivity() {
        lastModelActivityDate = Date()
    }

    private func handleDictationTurnFinished() {
        touchModelActivity()
        scheduleImmediateUnloadIfNeeded()
    }

    private func scheduleImmediateUnloadIfNeeded() {
        guard !isTerminating,
              modelUnloadTimeout == .immediately,
              !dictationCoordinator.isBusy,
              !isTranscribingFile else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self,
                  !self.isTerminating,
                  self.modelUnloadTimeout == .immediately,
                  !self.dictationCoordinator.isBusy,
                  !self.isTranscribingFile else {
                return
            }
            await self.unloadSpeechModels()
        }
    }

    private func saveRecordingAsync(
        forRecordID recordID: UUID,
        samples: [Float],
        sampleRate: Double,
        timestamp: Date
    ) {
        guard recordingRetentionPeriod.shouldSaveAudio, !samples.isEmpty else {
            return
        }
        let store = historyStore
        Task.detached(priority: .utility) { [weak self] in
            guard let fileName = store.saveRecording(
                samples: samples,
                sampleRate: sampleRate,
                timestamp: timestamp
            ) else {
                return
            }
            await MainActor.run { [weak self] in
                guard let self else {
                    store.deleteRecording(named: fileName)
                    return
                }
                guard self.recordingRetentionPeriod.shouldSaveAudio,
                      let index = self.recentDictations.firstIndex(where: { $0.id == recordID }) else {
                    store.deleteRecording(named: fileName)
                    return
                }
                self.recentDictations[index].audioFileName = fileName
                if self.lastDictation?.id == recordID {
                    self.lastDictation = self.recentDictations[index]
                }
                self.historyStore.save(self.recentDictations)
            }
        }
    }

    private func startIdleUnloadWatcher() {
        idleUnloadWatcherTask?.cancel()
        idleUnloadWatcherTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    break
                }
                guard !Task.isCancelled, let self, !self.isTerminating else { break }

                let timeout = self.modelUnloadTimeout
                // `.immediately` is handled right after a dictation finishes, never on the timer.
                guard timeout != .immediately, let limitSeconds = timeout.timeoutSeconds else {
                    continue
                }

                if self.dictationCoordinator.isBusy || self.isTranscribingFile {
                    self.touchModelActivity()
                    continue
                }

                guard case .ready = self.speechEngineState else {
                    continue
                }

                let idleSeconds = Date().timeIntervalSince(self.lastModelActivityDate)
                if idleSeconds >= limitSeconds {
                    await self.unloadSpeechModels()
                }
            }
        }
    }

    // MARK: - Onboarding Helpers

    func completeOnboarding() {
        hasCompletedOnboarding = true
        onboardingStepIndex = 0
        isShowingOnboarding = false
    }

    func reopenOnboarding() {
        onboardingStepIndex = 0
        isShowingOnboarding = true
    }

    // MARK: - Login Item Helpers

    @discardableResult
    func setOpenAtLogin(_ enabled: Bool) -> Bool {
        loginItemError = nil
        do {
            try loginItemService.setEnabled(enabled)
            return true
        } catch {
            loginItemError = error.localizedDescription
            return false
        }
    }

    func openLoginItemsSettings() {
        loginItemService.openLoginItemsSettings()
    }

    func markOpenAtLoginPrompted() {
        loginItemService.markPrompted()
    }

    // MARK: - Hotkey Management

    @discardableResult
    func updatePrimaryHotkey(_ newBinding: HotkeyBinding) -> Bool {
        let result = hotkeyService.updateBinding(newBinding)
        switch result {
        case let .success(accepted):
            primaryHotkeyBinding = accepted
            hotkeyValidationMessage = nil
            return true
        case let .failure(error):
            hotkeyValidationMessage = error.localizedDescription
            return false
        }
    }

    func resetPrimaryHotkey() {
        hotkeyService.resetBindingToDefault()
        primaryHotkeyBinding = hotkeyService.binding ?? .defaultPrimary
        hotkeyValidationMessage = nil
    }

    // MARK: - Vocabulary & Snippets

    func addVocabularyEntry(spoken: String, replacement: String, kind: VocabularyKind = .spelling) {
        let trimmedSpoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSpoken.isEmpty, !trimmedReplacement.isEmpty else {
            return
        }
        let entry = VocabularyEntry(
            spoken: trimmedSpoken,
            replacement: trimmedReplacement,
            kind: kind,
            isEnabled: true
        )
        vocabularyEntries.append(entry)
        vocabularyStore.save(vocabularyEntries)
    }

    func updateVocabularyEntry(_ entry: VocabularyEntry) {
        guard let index = vocabularyEntries.firstIndex(where: { $0.id == entry.id }) else {
            return
        }
        let trimmedSpoken = entry.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReplacement = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSpoken.isEmpty, !trimmedReplacement.isEmpty else {
            return
        }
        var updated = entry
        updated.spoken = trimmedSpoken
        updated.replacement = trimmedReplacement
        vocabularyEntries[index] = updated
        vocabularyStore.save(vocabularyEntries)
    }

    func toggleVocabularyEntry(id: UUID) {
        guard let index = vocabularyEntries.firstIndex(where: { $0.id == id }) else {
            return
        }
        vocabularyEntries[index].isEnabled.toggle()
        vocabularyStore.save(vocabularyEntries)
    }

    func deleteVocabularyEntry(id: UUID) {
        vocabularyEntries.removeAll { $0.id == id }
        vocabularyStore.save(vocabularyEntries)
    }

    // MARK: - History & Weekly Stats

    func recordCompleted(_ record: LastDictationRecord) {
        touchModelActivity()
        lastDictation = record
        recentDictations.insert(record, at: 0)
        if recentDictations.count > Self.maxRecentDictations {
            var excess = recentDictations.count - Self.maxRecentDictations
            var idx = recentDictations.count - 1
            while excess > 0 && idx >= 0 {
                if !recentDictations[idx].isFavorite {
                    let dropped = recentDictations.remove(at: idx)
                    historyStore.deleteRecording(named: dropped.audioFileName)
                    excess -= 1
                }
                idx -= 1
            }
        }
        historyStore.save(recentDictations)
        weeklyStats = historyStore.recordDictatedText(record.finalText, at: record.timestamp)
        pruneExpiredRecordings()
        scheduleImmediateUnloadIfNeeded()
    }

    func toggleFavorite(id: UUID) {
        guard let index = recentDictations.firstIndex(where: { $0.id == id }) else { return }
        recentDictations[index].isFavorite.toggle()
        if lastDictation?.id == id {
            lastDictation = recentDictations[index]
        }
        historyStore.save(recentDictations)
    }

    func deleteRecentDictation(id: UUID) {
        guard let index = recentDictations.firstIndex(where: { $0.id == id }) else { return }
        let removed = recentDictations.remove(at: index)
        historyStore.deleteRecording(named: removed.audioFileName)
        if lastDictation?.id == id {
            lastDictation = recentDictations.first
        }
        historyStore.save(recentDictations)
    }

    func openRecordingsFolder() {
        historyStore.ensureRecordingsDirectoryExists()
        NSWorkspace.shared.open(historyStore.recordingsDirectoryURL)
    }

    func recordingURL(for record: LastDictationRecord) -> URL? {
        historyStore.recordingURL(for: record.audioFileName)
    }

    func pruneExpiredRecordings() {
        let updated = historyStore.pruneRecordings(
            in: recentDictations,
            retention: recordingRetentionPeriod
        )
        if updated != recentDictations {
            recentDictations = updated
            if let currentLastID = lastDictation?.id {
                lastDictation = recentDictations.first(where: { $0.id == currentLastID }) ?? recentDictations.first
            }
            historyStore.save(recentDictations)
        }
    }

    func retranscribeRecentDictation(id: UUID) {
        guard let record = recentDictations.first(where: { $0.id == id }),
              let audioURL = recordingURL(for: record) else {
            return
        }
        transcribeAudioFile(at: audioURL)
    }

    func refreshWeeklyStats() {
        weeklyStats = historyStore.currentWeeklyStats()
    }

    func clearRecentDictations() {
        recentDictations.removeAll()
        lastDictation = nil
        historyStore.clear(includeRecordings: true)
    }

    func flushHistory() {
        if recentDictations.isEmpty {
            return
        }
        historyStore.save(recentDictations)
    }

    var textProcessingOptions: TextProcessingOptions {
        TextProcessingOptions(
            isEnabled: isCleanupEnabled,
            removeFillers: removeFillerWords,
            normalizePunctuation: isCleanupEnabled,
            capitalizeSentences: isCleanupEnabled,
            useContextualAI: isContextualAIEnabled,
            vocabularyEntries: vocabularyEntries,
            voiceCommandsEnabled: voiceCommandsEnabled,
            appendTrailingSpace: appendTrailingSpace
        )
    }

    // MARK: - Model Catalog & Switching

    func isRecommendedModel(_ choice: ASRModelChoice) -> Bool {
        modelManager.isRecommended(choice)
    }

    func selectAndLoadModel(_ id: String) async {
        guard !dictationCoordinator.isBusy else {
            modelActionError = "Finish or cancel your active dictation before switching models."
            return
        }
        guard !isTranscribingFile else {
            modelActionError = "Finish or cancel your active audio file transcription before switching models."
            return
        }
        guard !isSwitchingModel else { return }

        let previousModelID = modelManager.selectedModelID
        isSwitchingModel = true
        modelActionError = nil
        defer { isSwitchingModel = false }

        do {
            try modelManager.selectModel(id)
            if modelManager.isInstalled(id),
               case let .ready(asrDirectory, vadModelDirectory) = modelManager.state {
                speechEngineState = .loading
                try await speechEngine.loadModels(
                    asrDirectory: asrDirectory,
                    vadModelDirectory: vadModelDirectory,
                    modelID: id
                )
                speechEngineState = await speechEngine.state
                touchModelActivity()
            }
        } catch {
            if previousModelID != id {
                try? modelManager.selectModel(previousModelID)
            }
            speechEngineState = await speechEngine.state
            modelActionError = error.localizedDescription
        }
    }

    func installModel(_ id: String) async {
        modelActionError = nil
        do {
            try await modelManager.installModel(id)
            modelManager.refreshInstalledModels()
            if id == modelManager.selectedModelID,
               !dictationCoordinator.isBusy,
               !isTranscribingFile,
               case let .ready(asrDirectory, vadModelDirectory) = modelManager.state {
                speechEngineState = .loading
                try await speechEngine.loadModels(
                    asrDirectory: asrDirectory,
                    vadModelDirectory: vadModelDirectory,
                    modelID: id
                )
                speechEngineState = await speechEngine.state
                touchModelActivity()
            }
        } catch ModelManagerError.cancelled {
            return
        } catch is CancellationError {
            return
        } catch {
            speechEngineState = await speechEngine.state
            modelActionError = error.localizedDescription
        }
    }

    func deleteModel(_ id: String) {
        modelActionError = nil
        do {
            try modelManager.deleteModel(id)
        } catch {
            modelActionError = error.localizedDescription
        }
    }

    // MARK: - Audio File Transcription

    func transcribeAudioFile(at url: URL) {
        cancelFileTranscription()

        guard !dictationCoordinator.isBusy else {
            fileTranscriptionError = "Finish or cancel your active dictation before transcribing an audio file."
            return
        }
        guard AudioFileTranscriber.isSupportedFileURL(url) else {
            fileTranscriptionError = AudioFileTranscriberError.unsupportedFormat(url.pathExtension.lowercased()).localizedDescription
            return
        }

        let taskID = UUID()
        fileTranscriptionTaskID = taskID
        isTranscribingFile = true
        fileTranscriptionProgress = 0
        fileTranscriptionResult = nil
        fileTranscriptionError = nil

        fileTranscriptionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.fileTranscriptionTaskID == taskID {
                    self.isTranscribingFile = false
                    self.fileTranscriptionTask = nil
                    self.fileTranscriptionTaskID = nil
                    self.touchModelActivity()
                    self.scheduleImmediateUnloadIfNeeded()
                }
            }

            do {
                await self.loadSpeechModelsIfReady()
                try Task.checkCancellation()

                guard case .ready = self.speechEngineState else {
                    self.fileTranscriptionError = "Download and load a local speech model in Audio & Models first."
                    return
                }

                let rawResult = try await AudioFileTranscriber.transcribeFile(
                    at: url,
                    using: self.speechEngine,
                    onProgress: { [weak self] progress in
                        Task { @MainActor in
                            self?.fileTranscriptionProgress = progress
                        }
                    }
                )
                try Task.checkCancellation()

                guard rawResult.speechDetected,
                      !rawResult.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.fileTranscriptionResult = rawResult
                    self.fileTranscriptionProgress = 1.0
                    return
                }

                var options = self.textProcessingOptions
                options.isPartial = false
                options.voiceCommandsEnabled = false
                let processed = await self.textProcessor.processAsync(rawResult.text, options: options)
                try Task.checkCancellation()

                let finalText = processed.processedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? rawResult.text
                    : processed.processedText

                let completedResult = AudioFileTranscriptionResult(
                    text: finalText,
                    fileName: rawResult.fileName,
                    audioDuration: rawResult.audioDuration,
                    processingDuration: rawResult.processingDuration,
                    chunkCount: rawResult.chunkCount,
                    speechDetected: rawResult.speechDetected
                )
                self.fileTranscriptionResult = completedResult
                self.fileTranscriptionProgress = 1.0

                // File transcription saves directly to Recent without modifying the clipboard.
                let record = LastDictationRecord(
                    rawText: rawResult.text,
                    finalText: finalText,
                    didApplyCleanup: processed.didApplyCleanup,
                    usedFallback: processed.usedFallback,
                    didApplyContextualAI: processed.didApplyContextualAI,
                    outcome: .pasted,
                    timestamp: Date()
                )
                self.recordCompleted(record)
            } catch is CancellationError {
                return
            } catch {
                self.fileTranscriptionError = error.localizedDescription
            }
        }
    }

    func cancelFileTranscription() {
        fileTranscriptionTask?.cancel()
        fileTranscriptionTask = nil
        fileTranscriptionTaskID = nil
        isTranscribingFile = false
        fileTranscriptionProgress = 0
        scheduleImmediateUnloadIfNeeded()
    }

    func clearFileTranscriptionResult() {
        fileTranscriptionResult = nil
        fileTranscriptionError = nil
        fileTranscriptionProgress = 0
    }

    // MARK: - HUD & Dictation Controls

    func resetPillPosition() {
        hudController.resetPosition()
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
            try await speechEngine.loadModels(
                asrDirectory: asrDirectory,
                vadModelDirectory: vadModelDirectory,
                modelID: modelManager.selectedModelID
            )
            speechEngineState = await speechEngine.state
            touchModelActivity()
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
        guard !dictationCoordinator.isBusy, !isTranscribingFile else {
            return
        }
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

    /// Writes plain text persistently to `NSPasteboard.general`, cancelling any pending transient paste restore.
    @discardableResult
    func copyTextToClipboard(_ text: String) -> Bool {
        if textInsertionService.copyTextPermanently(text) {
            return true
        }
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
        idleUnloadWatcherTask?.cancel()
        idleUnloadWatcherTask = nil
        cancelFileTranscription()
        for resource in registeredResources.reversed() {
            resource.stopAndCleanUp()
        }
        registeredResources.removeAll()
    }
}

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Polished 6-step onboarding flow inspired by Handy's onboarding, styled cohesively
/// with Hush's warm graph-paper / `DoodlePanel` visual aesthetic.
struct OnboardingView: View {
    @Bindable var appState: AppState

    enum Step: Int, CaseIterable, Identifiable {
        case welcome = 0
        case permissions = 1
        case model = 2
        case demo = 3
        case tryIt = 4
        case done = 5

        var id: Int { rawValue }

        var shortLabel: String {
            switch self {
            case .welcome: return "Welcome"
            case .permissions: return "Permissions"
            case .model: return "Speech Model"
            case .demo: return "How It Works"
            case .tryIt: return "Try It"
            case .done: return "All Set"
            }
        }
    }

    private enum PermissionRowStatus: Equatable {
        case needed
        case waiting
        case granted
    }

    private enum DemoMode: String, CaseIterable, Identifiable {
        case toggle
        case hold

        var id: String { rawValue }

        var title: String {
            switch self {
            case .toggle: return "Press to toggle"
            case .hold: return "Hold to talk"
            }
        }

        var preference: ShortcutActivationPreference {
            switch self {
            case .toggle: return .toggle
            case .hold: return .hold
            }
        }
    }

    private enum DemoPillPhase: Equatable {
        case hidden
        case listening
        case processing
        case pasted
    }

    private enum DemoPointerPhase: Equatable {
        case rest
        case field
        case hidden
    }

    private struct HotkeyPreset: Identifiable {
        let id: String
        let binding: HotkeyBinding
        let note: String

        static let all: [HotkeyPreset] = [
            HotkeyPreset(
                id: "opt-space",
                binding: HotkeyBinding(keyCode: UInt16(kVK_Space), modifiers: .option),
                note: "Default"
            ),
            HotkeyPreset(
                id: "ctrl-space",
                binding: HotkeyBinding(keyCode: UInt16(kVK_Space), modifiers: .control),
                note: "Classic"
            ),
            HotkeyPreset(
                id: "opt-shift-space",
                binding: HotkeyBinding(keyCode: UInt16(kVK_Space), modifiers: [.option, .shift]),
                note: "Extra safe"
            ),
            HotkeyPreset(
                id: "ctrl-shift-space",
                binding: HotkeyBinding(keyCode: UInt16(kVK_Space), modifiers: [.control, .shift]),
                note: "No conflicts"
            ),
            HotkeyPreset(
                id: "cmd-shift-space",
                binding: HotkeyBinding(keyCode: UInt16(kVK_Space), modifiers: [.command, .shift]),
                note: "Quick reach"
            ),
            HotkeyPreset(
                id: "f5",
                binding: HotkeyBinding(keyCode: UInt16(kVK_F5), modifiers: []),
                note: "Single key"
            ),
            HotkeyPreset(
                id: "f6",
                binding: HotkeyBinding(keyCode: UInt16(kVK_F6), modifiers: []),
                note: "Single key"
            )
        ]
    }

    private static let samplePhrases: [String] = [
        "The quick brown fox jumps over the lazy dog.",
        "Remind me to review the project notes tomorrow at nine.",
        "Testing one two three, private voice typing feels instant."
    ]

    // MARK: - Navigation & Flow State

    @State private var currentStep: Step = .welcome
    @State private var isMovingForward: Bool = true
    @State private var returnToDone: Bool = false
    @State private var heroAppeared: Bool = false

    // MARK: - Permissions State

    @State private var micWaiting: Bool = false
    @State private var accessibilityWaiting: Bool = false
    @State private var micRequestedOnce: Bool = false
    @State private var accessibilityGrantedDuringSession: Bool = false
    @State private var bothGrantedInitially: Bool = false
    @State private var isAutoAdvancingFromPermissions: Bool = false
    @State private var permissionsPollTask: Task<Void, Never>?
    @State private var autoAdvanceTask: Task<Void, Never>?

    // MARK: - Model Selection & Download State

    @State private var draftModelID: String = ""
    @State private var extraCatalogModelID: String?
    @State private var showAllModels: Bool = false
    @State private var lastStartedDownloadModelID: String?
    @State private var sawDownloadActive: Bool = false

    // MARK: - Demo Animation State

    @State private var demoChapter: DemoMode = .toggle
    @State private var demoActivePhrase: Int = 0
    @State private var demoPointer: DemoPointerPhase = .rest
    @State private var demoClickPulse: Int = 0
    @State private var demoFieldFocused: Bool = false
    @State private var demoKeysPressed: Bool = false
    @State private var demoPillPhase: DemoPillPhase = .hidden
    @State private var demoText: String = ""
    @State private var demoLanded: Bool = false
    @State private var demoLoopTask: Task<Void, Never>?
    @State private var demoBarPhase: Int = 0

    // MARK: - Try It Sandbox State

    @State private var testTranscript: String = ""
    @State private var samplePhraseIndex: Int = 0
    @State private var isMicCheckRunning: Bool = false
    @State private var tryItInitialDictationID: UUID?
    @State private var tryItCelebrationPop: Bool = false
    @State private var copiedOnlyDictationText: String?
    @FocusState private var isTestFieldFocused: Bool

    // MARK: - Done State

    @State private var openAtLoginDraft: Bool = false

    // MARK: - Inline Shortcut Recording State

    @State private var isRecordingDemoShortcut: Bool = false
    @State private var demoShortcutMonitor: Any? = nil

    // MARK: - Computed Model Properties

    private var supportedModels: [ASRModelChoice] {
        appState.availableModels.filter(\.isSupportedOnCurrentMac)
    }

    private var activeModelID: String {
        if !draftModelID.isEmpty, supportedModels.contains(where: { $0.id == draftModelID }) {
            return draftModelID
        }
        return appState.selectedModelID
    }

    private var activeModel: ASRModelChoice? {
        supportedModels.first(where: { $0.id == activeModelID })
            ?? appState.availableModels.first(where: { $0.id == activeModelID })
            ?? supportedModels.first
    }

    private var recommendedModel: ASRModelChoice? {
        supportedModels.first(where: { appState.isRecommendedModel($0) }) ?? supportedModels.first
    }

    private var curatedModelPicks: [ASRModelChoice] {
        var picks: [ASRModelChoice] = []
        if let rec = recommendedModel {
            picks.append(rec)
        }
        let preferredExtras = [
            ASRModelChoice.phonon25.id,
            ASRModelChoice.fastEnglish.id,
            ASRModelChoice.compactMultilingual.id,
            ASRModelChoice.lightningLite.id,
            ASRModelChoice.multilingual.id,
            ASRModelChoice.ultra.id
        ]
        for id in preferredExtras where picks.count < 3 {
            if let model = supportedModels.first(where: { $0.id == id }),
               !picks.contains(where: { $0.id == model.id }) {
                picks.append(model)
            }
        }
        for model in supportedModels where picks.count < 3 {
            if !picks.contains(where: { $0.id == model.id }) {
                picks.append(model)
            }
        }
        return picks
    }

    private var displayedModelID: String {
        appState.downloadingModelID ?? lastStartedDownloadModelID ?? activeModelID
    }

    private var displayedModel: ASRModelChoice? {
        appState.availableModels.first(where: { $0.id == displayedModelID }) ?? activeModel
    }

    private var modelDownloadProgress: Double {
        let id = displayedModelID
        return min(1.0, max(0.0, appState.modelDownloadProgress[id] ?? 0))
    }

    private var isDisplayedModelInstalled: Bool {
        appState.installedModelIDs.contains(displayedModelID)
    }

    private var isSelectedModelInstalled: Bool {
        appState.installedModelIDs.contains(activeModelID)
    }

    private var isDownloadingModel: Bool {
        appState.downloadingModelID != nil
    }

    private var isVerifyingModel: Bool {
        if case .verifying = appState.modelManager.state {
            return true
        }
        return false
    }

    private var modelFailureMessage: String? {
        guard !isDisplayedModelInstalled, !isDownloadingModel, !isVerifyingModel else {
            return nil
        }
        if case let .failed(reason) = appState.modelManager.state {
            return reason
        }
        if lastStartedDownloadModelID != nil, let actionError = appState.modelActionError, !actionError.isEmpty {
            return actionError
        }
        return nil
    }

    private var bothPermissionsGranted: Bool {
        appState.permissionsService.isMicrophoneAuthorized
            && appState.permissionsService.isAccessibilityTrusted
    }

    private var micStatus: PermissionRowStatus {
        if appState.permissionsService.isMicrophoneAuthorized {
            return .granted
        }
        return micWaiting ? .waiting : .needed
    }

    private var accessibilityStatus: PermissionRowStatus {
        if appState.permissionsService.isAccessibilityTrusted {
            return .granted
        }
        return accessibilityWaiting ? .waiting : .needed
    }

    private var didDictateInSandbox: Bool {
        !testTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (appState.lastDictation?.id != tryItInitialDictationID && appState.lastDictation != nil)
    }

    private var sandboxWordCount: Int {
        let source = testTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (copiedOnlyDictationText ?? "")
            : testTranscript
        return source.split { $0.isWhitespace || $0.isNewline }.count
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            DoodlePaperBackground()

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 28)
                    .padding(.top, 20)
                    .padding(.bottom, 12)

                DoodleRowDivider()
                    .opacity(0.65)
                    .padding(.horizontal, 28)

                ScrollView {
                    ZStack {
                        stepContent
                            .id(currentStep)
                            .transition(stepTransition)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)

                DoodleRowDivider()
                    .opacity(0.65)
                    .padding(.horizontal, 28)

                footerBar
                    .padding(.horizontal, 28)
                    .padding(.vertical, 15)
            }
        }
        .preferredColorScheme(.light)
        .frame(minWidth: 640, idealWidth: 740, minHeight: 540, idealHeight: 650)
        .onAppear {
            handleOnAppear()
        }
        .onChange(of: currentStep) { oldStep, newStep in
            handleStepChange(from: oldStep, to: newStep)
        }
        .onChange(of: appState.downloadingModelID) { _, newValue in
            if newValue != nil {
                sawDownloadActive = true
            }
        }
        .onChange(of: appState.dictationCoordinator.state) { _, newState in
            // Real dictation always wins the microphone over the standalone mic meter.
            if newState != .idle, isMicCheckRunning {
                stopMicCheckIfRunning()
            }
        }
        .onChange(of: appState.lastDictation?.id) { _, newID in
            guard currentStep == .tryIt, let newID, newID != tryItInitialDictationID else { return }
            if testTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let latest = appState.lastDictation {
                copiedOnlyDictationText = latest.finalText
            }
            triggerCelebrationPop()
        }
        .onChange(of: testTranscript) { oldValue, newValue in
            guard currentStep == .tryIt else { return }
            let wasEmpty = oldValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isNowNonEmpty = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if isNowNonEmpty {
                copiedOnlyDictationText = nil
                if wasEmpty {
                    triggerCelebrationPop()
                }
            }
        }
        .onDisappear {
            stopDemoShortcutRecording()
            cancelAllBackgroundTasks()
        }
    }

    private var stepTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: isMovingForward ? .trailing : .leading)
                .combined(with: .opacity),
            removal: .move(edge: isMovingForward ? .leading : .trailing)
                .combined(with: .opacity)
        )
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                HushBrandMark(size: 26)
                Text("Hush")
                    .font(.system(size: 19, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .padding(.bottom, 2)
                    .overlay(alignment: .bottom) {
                        ScribbleUnderline()
                            .stroke(DoodleTheme.Colors.coral, style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
                            .frame(height: 5)
                    }
            }

            Spacer()

            Text("\(currentStep.rawValue + 1) · \(currentStep.shortLabel)")
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(DoodleTheme.Colors.paperBright, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(DoodleTheme.Colors.ink.opacity(0.14), lineWidth: DoodleTheme.Stroke.hairline)
                )

            Spacer()

            HStack(spacing: 6) {
                ForEach(Step.allCases) { step in
                    let isCurrent = step == currentStep
                    let isPast = step.rawValue < currentStep.rawValue
                    Button {
                        guard isPast || isCurrent else { return }
                        navigate(to: step, forward: false)
                    } label: {
                        Capsule()
                            .fill(
                                isCurrent
                                    ? HushTheme.brandAccent
                                    : (isPast
                                        ? HushTheme.brandAccent.opacity(0.45)
                                        : DoodleTheme.Colors.ink.opacity(0.14))
                            )
                            .frame(width: isCurrent ? 22 : 8, height: 7)
                    }
                    .buttonStyle(.plain)
                    .disabled(!isPast && !isCurrent)
                    .accessibilityLabel("Step \(step.rawValue + 1): \(step.shortLabel)")
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.8), value: currentStep)

            if appState.hasCompletedOnboarding && currentStep != .welcome && currentStep != .done {
                DoodleCompactButton(
                    title: "Close",
                    symbol: "xmark",
                    accent: DoodleTheme.Colors.paperWarm,
                    height: 26
                ) {
                    cancelAllBackgroundTasks()
                    appState.isShowingOnboarding = false
                }
                .accessibilityLabel("Close setup guide")
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            if currentStep == .welcome {
                Button("Skip setup") {
                    finishOnboarding()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.5))
            } else {
                DoodleCompactButton(
                    title: returnToDone && currentStep == .model ? "Back to Done" : "Back",
                    symbol: "chevron.left",
                    accent: DoodleTheme.Colors.paperWarm,
                    height: 34
                ) {
                    handleBack()
                }
            }

            Spacer(minLength: 8)

            footerCenterHint

            Spacer(minLength: 8)

            footerPrimaryButton
        }
    }

    @ViewBuilder
    private var footerCenterHint: some View {
        switch currentStep {
        case .permissions:
            if isAutoAdvancingFromPermissions {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(HushTheme.brandAccent)
                    Text("All set — continuing…")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(HushTheme.brandAccent)
                }
            } else if !bothPermissionsGranted {
                Button("Skip for now") {
                    navigate(to: .model, forward: true)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.52))
            }
        case .model:
            if !isSelectedModelInstalled {
                Text("Downloads in the background while you continue.")
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.58))
                    .lineLimit(1)
            }
        case .demo, .tryIt:
            downloadStatusBar
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var footerPrimaryButton: some View {
        switch currentStep {
        case .welcome:
            DoodleCompactButton(
                title: "Get Started",
                symbol: "arrow.right",
                accent: DoodleTheme.Colors.surfaceButter,
                height: 36,
                showsStrongBorder: true
            ) {
                navigate(to: .permissions, forward: true)
            }
        case .permissions:
            DoodleCompactButton(
                title: "Continue",
                symbol: "chevron.right",
                accent: bothPermissionsGranted ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.paperWarm,
                height: 36,
                showsStrongBorder: bothPermissionsGranted
            ) {
                autoAdvanceTask?.cancel()
                isAutoAdvancingFromPermissions = false
                navigate(to: .model, forward: true)
            }
        case .model:
            let model = activeModel
            let alreadyDownloading = appState.downloadingModelID == activeModelID
            let isInstalled = isSelectedModelInstalled
            let title: String = if isInstalled || alreadyDownloading {
                returnToDone ? "Done" : "Continue"
            } else if let size = model?.formattedSize {
                "Download (\(size))"
            } else {
                "Download"
            }
            DoodleCompactButton(
                title: title,
                symbol: isInstalled || alreadyDownloading ? "chevron.right" : "arrow.down.circle.fill",
                accent: isInstalled ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.surfaceButter,
                height: 36,
                showsStrongBorder: true
            ) {
                confirmModelChoice()
            }
        case .demo:
            if modelFailureMessage != nil {
                DoodleCompactButton(
                    title: "Retry Download",
                    symbol: "arrow.clockwise",
                    accent: DoodleTheme.Colors.surfaceCoral,
                    height: 36,
                    showsStrongBorder: true
                ) {
                    retryModelDownload()
                }
            } else {
                DoodleCompactButton(
                    title: "Try It",
                    symbol: "chevron.right",
                    accent: isDisplayedModelInstalled ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.surfaceButter,
                    height: 36,
                    showsStrongBorder: true
                ) {
                    navigate(to: .tryIt, forward: true)
                }
            }
        case .tryIt:
            DoodleCompactButton(
                title: didDictateInSandbox ? "Finish" : "Skip",
                symbol: didDictateInSandbox ? "checkmark" : "chevron.right",
                accent: didDictateInSandbox ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.paperWarm,
                height: 36,
                showsStrongBorder: didDictateInSandbox
            ) {
                navigate(to: .done, forward: true)
            }
        case .done:
            DoodleCompactButton(
                title: "Start Using Hush",
                symbol: "checkmark",
                accent: DoodleTheme.Colors.surfaceSage,
                height: 36,
                showsStrongBorder: true
            ) {
                finishOnboarding()
            }
        }
    }

    // MARK: - Step Routing

    @ViewBuilder
    private var stepContent: some View {
        switch currentStep {
        case .welcome:
            welcomeStep
        case .permissions:
            permissionsStep
        case .model:
            modelStep
        case .demo:
            demoStep
        case .tryIt:
            tryItStep
        case .done:
            doneStep
        }
    }

    // MARK: - Step 1: Welcome

    private var welcomeStep: some View {
        VStack(spacing: 18) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(DoodleTheme.Colors.surfaceButter)
                        .frame(width: 84, height: 84)
                        .overlay(
                            Circle()
                                .stroke(DoodleTheme.Colors.ink.opacity(0.82), lineWidth: DoodleTheme.Stroke.standard)
                        )
                        .shadow(color: DoodleTheme.Colors.ink.opacity(0.08), radius: 6, x: 0, y: 3)

                    HushBrandMark(size: 54)
                        .rotationEffect(.degrees(heroAppeared ? 0 : -10))
                        .scaleEffect(heroAppeared ? 1.0 : 0.88)
                }
                .padding(.top, 8)

                VStack(spacing: 8) {
                    HStack(spacing: 0) {
                        Text("Meet ")
                        Text("Hush")
                            .padding(.bottom, 3)
                            .overlay(alignment: .bottom) {
                                ScribbleUnderline()
                                    .stroke(DoodleTheme.Colors.coral, style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
                                    .frame(height: 6)
                            }
                    }
                    .font(.system(size: 30, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)

                    Text("Private voice typing for your Mac")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.85))

                    Text("Speak naturally and paste cleanly into any app. Everything runs 100% locally on Apple Silicon.")
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
            }

            DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 18) {
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        iconTile(symbol: "keyboard", color: DoodleTheme.Colors.blue)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Works everywhere")
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                            HStack(spacing: 5) {
                                Text("Press")
                                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                                ShortcutPartsKeycapsView(
                                    parts: appState.primaryHotkeyBinding.displayParts,
                                    fontSize: 10.5,
                                    height: 20
                                )
                                Text("in any text box to dictate.")
                                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                            }
                        }
                        Spacer()
                    }

                    DoodleRowDivider()

                    featureRow(
                        icon: "lock.shield.fill",
                        color: HushTheme.brandAccent,
                        title: "100% local & private",
                        detail: "Your voice, speech models, and transcripts never leave your Mac."
                    )

                    DoodleRowDivider()

                    featureRow(
                        icon: "bolt.fill",
                        color: DoodleTheme.Colors.orange,
                        title: "Smart idle unloading",
                        detail: "Unloads models automatically when idle so your Mac stays fast and cool."
                    )
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(HushTheme.brandAccent)
                Text("No accounts  ·  No cloud uploads  ·  Works offline")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.62))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(DoodleTheme.Colors.surfaceSage, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(HushTheme.brandAccent.opacity(0.32), lineWidth: DoodleTheme.Stroke.hairline)
            )
        }
        .onAppear {
            withAnimation(.spring(response: 0.48, dampingFraction: 0.68)) {
                heroAppeared = true
            }
        }
    }

    // MARK: - Step 2: Permissions

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Allow access")
                    .font(.system(size: 24, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                Text("Hush needs two macOS permissions to hear you and type into other apps.")
                    .font(.system(size: 13.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.66))
            }

            if bothPermissionsGranted {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(HushTheme.brandAccent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(bothGrantedInitially ? "Both permissions are already allowed!" : "Awesome — both permissions are granted!")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                        Text(isAutoAdvancingFromPermissions ? "Moving to speech model selection…" : "You're ready to pick a speech model.")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                    }
                    Spacer()
                }
                .padding(12)
                .background(DoodleTheme.Colors.surfaceSage, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(HushTheme.brandAccent.opacity(0.55), lineWidth: DoodleTheme.Stroke.thin)
                )
            }

            permissionCard(
                icon: "mic.fill",
                color: DoodleTheme.Colors.coral,
                title: "Microphone",
                detail: micStatus == .waiting
                    ? "Enable Hush in System Settings → Privacy & Security → Microphone."
                    : "Lets Hush hear your voice when you press your dictation shortcut.",
                status: micStatus,
                isHighlightedNext: !appState.permissionsService.isMicrophoneAuthorized,
                actionTitle: micRequestedOnce ? "Open Settings" : "Allow Mic",
                onAction: requestMicrophoneAccess,
                onOpenSettings: {
                    appState.permissionsService.openMicrophoneSystemSettings()
                }
            )

            permissionCard(
                icon: "hand.raised.fill",
                color: DoodleTheme.Colors.blue,
                title: "Accessibility",
                detail: accessibilityStatus == .waiting
                    ? "Toggle Hush on in System Settings → Privacy & Security → Accessibility."
                    : "Lets Hush listen for your global shortcut and paste text at your cursor.",
                status: accessibilityStatus,
                isHighlightedNext: appState.permissionsService.isMicrophoneAuthorized && !appState.permissionsService.isAccessibilityTrusted,
                actionTitle: "Allow Access",
                onAction: requestAccessibilityAccess,
                onOpenSettings: {
                    appState.permissionsService.openAccessibilitySettings()
                }
            )

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(bothPermissionsGranted ? HushTheme.brandAccent : DoodleTheme.Colors.yellow)
                        .frame(width: 7, height: 7)
                    Text(bothPermissionsGranted ? "All permissions active" : "Checking live — no need to press refresh")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.58))
                }

                Spacer()

                if accessibilityGrantedDuringSession {
                    Button("Shortcut not responding? Relaunch Hush") {
                        appState.permissionsService.relaunchApplication()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.blue)
                    .underline()
                } else {
                    DoodleCompactButton(
                        title: "Refresh",
                        symbol: "arrow.clockwise",
                        accent: DoodleTheme.Colors.paperWarm,
                        height: 28
                    ) {
                        appState.refreshPermissionsAndHotkey()
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Step 3: Speech Model

    private var modelStep: some View {
        let extraModel: ASRModelChoice? = {
            guard let extraID = extraCatalogModelID,
                  !curatedModelPicks.contains(where: { $0.id == extraID }) else {
                return nil
            }
            return supportedModels.first(where: { $0.id == extraID })
        }()

        let visibleCards = curatedModelPicks + (extraModel.map { [$0] } ?? [])

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose your speech model")
                    .font(.system(size: 24, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                Text("Downloaded once and cached privately on your Mac. You can switch anytime.")
                    .font(.system(size: 13.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.66))
            }

            if let error = appState.modelActionError, !error.isEmpty, !isDownloadingModel {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DoodleTheme.Colors.coral)
                    Text(error)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(3)
                    Spacer()
                    DoodleCompactButton(
                        title: "Retry",
                        symbol: "arrow.clockwise",
                        accent: DoodleTheme.Colors.paperBright,
                        height: 26
                    ) {
                        startModelDownload(activeModelID)
                    }
                }
                .padding(10)
                .background(DoodleTheme.Colors.surfaceCoral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(DoodleTheme.Colors.coral.opacity(0.6), lineWidth: DoodleTheme.Stroke.hairline)
                )
            }

            if !showAllModels {
                VStack(spacing: 9) {
                    ForEach(visibleCards) { model in
                        if model.id == activeModelID {
                            featuredModelCard(model)
                        } else {
                            compactModelRow(model)
                        }
                    }
                }
            } else {
                DoodlePanel(background: DoodleTheme.Colors.paperBright, cornerRadius: DoodleTheme.Radius.card, padding: 12) {
                    VStack(spacing: 0) {
                        ForEach(Array(supportedModels.enumerated()), id: \.element.id) { index, model in
                            if index > 0 {
                                DoodleRowDivider()
                                    .padding(.vertical, 6)
                            }
                            catalogTableRow(model)
                        }
                    }
                }
            }

            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    showAllModels.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: showAllModels ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                    Text(showAllModels ? "Show recommended picks" : "Show all models (\(supportedModels.count))")
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    Spacer()
                    if !showAllModels {
                        Text(
                            ASRModelChoice.phonon25.isSupportedOnCurrentMac
                                ? "Parakeet Ultra, Phonon 2.5 ANE & more"
                                : "Parakeet Ultra, Fast English & more"
                        )
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.5))
                    }
                }
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.78))
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(DoodleTheme.Colors.paperBright.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            DoodleTheme.Colors.ink.opacity(0.28),
                            style: StrokeStyle(lineWidth: 1.3, dash: showAllModels ? [] : [5, 4])
                        )
                )
            }
            .buttonStyle(DoodlePressStyle())
        }
    }

    private func featuredModelCard(_ model: ASRModelChoice) -> some View {
        let isRecommended = appState.isRecommendedModel(model)
        let isInstalled = appState.installedModelIDs.contains(model.id)
        let isDownloading = appState.downloadingModelID == model.id
        let progress = appState.modelDownloadProgress[model.id] ?? 0

        return DoodlePanel(
            background: DoodleTheme.Colors.surfaceSage,
            cornerRadius: DoodleTheme.Radius.card,
            padding: 16
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    radioDot(selected: true)

                    Text(isRecommended ? "RECOMMENDED" : "SELECTED")
                        .font(.system(size: 11, weight: .black, design: .rounded))
                        .tracking(0.6)
                        .foregroundStyle(HushTheme.brandAccent)

                    Text(model.badge)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.85))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(DoodleTheme.Colors.surfaceButter, in: Capsule())
                        .overlay(Capsule().stroke(DoodleTheme.Colors.ink.opacity(0.18), lineWidth: 1))

                    Spacer()

                    Text(model.formattedSize)
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.62))
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(model.technicalName)
                            .font(.system(size: 18, weight: .black, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)

                        if isInstalled {
                            Label("Installed", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundStyle(HushTheme.brandAccent)
                        }
                    }

                    Text(model.shortDescription)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                }

                HStack(spacing: 16) {
                    modelAttributeChip(icon: "globe", text: model.languagesSummary)
                    modelAttributeChip(icon: "memorychip", text: "\(model.recommendedMinimumMemoryGB) GB+ RAM")
                    modelAttributeChip(
                        icon: isInstalled ? "internaldrive.fill" : "arrow.down.circle",
                        text: isInstalled ? "Ready offline" : (isDownloading ? "Downloading \(Int((progress * 100).rounded()))%" : "One-time download")
                    )
                }

                if isDownloading {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: progress, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(HushTheme.brandAccent)
                        Text("Downloading privately in the background — \(Int((progress * 100).rounded()))%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.62))
                    }
                }
            }
        }
    }

    private func compactModelRow(_ model: ASRModelChoice) -> some View {
        let isInstalled = appState.installedModelIDs.contains(model.id)
        let isDownloading = appState.downloadingModelID == model.id
        let isRecommended = appState.isRecommendedModel(model)
        let progress = appState.modelDownloadProgress[model.id] ?? 0

        return Button {
            selectDraftModel(model.id, fromFullCatalog: false)
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    radioDot(selected: false)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(model.technicalName)
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)

                            Text(isRecommended ? "Recommended" : model.badge)
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(isRecommended ? HushTheme.brandAccent : DoodleTheme.Colors.ink.opacity(0.7))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    isRecommended ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.paperWarm,
                                    in: Capsule()
                                )
                        }

                        Text(model.languagesSummary)
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.58))
                    }

                    Spacer(minLength: 8)

                    if isInstalled {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(HushTheme.brandAccent)
                    } else if isDownloading {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(HushTheme.brandAccent)
                    }

                    Text(model.formattedSize)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.52))
                        .frame(minWidth: 58, alignment: .trailing)
                }

                if isDownloading {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(HushTheme.brandAccent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(DoodleTheme.Colors.paperBright, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(DoodleTheme.Colors.ink.opacity(0.24), lineWidth: DoodleTheme.Stroke.thin)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(DoodlePressStyle())
    }

    private func catalogTableRow(_ model: ASRModelChoice) -> some View {
        let isSelected = model.id == activeModelID
        let isRecommended = appState.isRecommendedModel(model)
        let isInstalled = appState.installedModelIDs.contains(model.id)
        let isDownloading = appState.downloadingModelID == model.id
        let progress = appState.modelDownloadProgress[model.id] ?? 0

        return Button {
            selectDraftModel(model.id, fromFullCatalog: true)
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 10) {
                    radioDot(selected: isSelected)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(model.technicalName)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                            if isRecommended {
                                Text("Recommended")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(HushTheme.brandAccent)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(DoodleTheme.Colors.surfaceSage, in: Capsule())
                            } else {
                                Text(model.badge)
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(DoodleTheme.Colors.paperWarm, in: Capsule())
                            }
                        }
                        Text("\(model.languagesSummary) · \(model.recommendedMinimumMemoryGB) GB+ RAM")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.56))
                    }

                    Spacer()

                    if isInstalled {
                        Text("Installed")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(HushTheme.brandAccent)
                    } else if isDownloading {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(HushTheme.brandAccent)
                    }

                    Text(model.formattedSize)
                        .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.55))
                        .frame(minWidth: 56, alignment: .trailing)
                }

                if isDownloading {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(HushTheme.brandAccent)
                        .padding(.leading, 26)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                isSelected ? DoodleTheme.Colors.surfaceSage : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 4: Interactive Demo

    private var demoStep: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text("How your shortcut works")
                    .font(.system(size: 24, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)

                demoInstructionSentence
            }

            demoLaptopMockup

            // Mode switcher & shortcut controls placed cleanly below the demo so they aren't confused with step tabs.
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text("Mode")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.55))

                    HStack(spacing: 6) {
                        ForEach(DemoMode.allCases) { mode in
                            let isSelected = demoChapter == mode
                            Button {
                                appState.shortcutActivationMode = mode.preference
                                startDemoLoop(mode: mode)
                            } label: {
                                Text(mode.title)
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundStyle(isSelected ? DoodleTheme.Colors.ink : DoodleTheme.Colors.ink.opacity(0.58))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        isSelected ? DoodleTheme.Colors.surfaceButter : DoodleTheme.Colors.paperBright,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .stroke(
                                                isSelected ? DoodleTheme.Colors.ink.opacity(0.82) : DoodleTheme.Colors.ink.opacity(0.18),
                                                lineWidth: isSelected ? DoodleTheme.Stroke.thin : DoodleTheme.Stroke.hairline
                                            )
                                    )
                            }
                            .buttonStyle(DoodlePressStyle())
                        }
                    }
                }

                // Shortcut bar: presets + custom key recording
                HStack(spacing: 10) {
                    Text("Your shortcut")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.6))

                    if isRecordingDemoShortcut {
                        Text("Press keys… (Esc to cancel)")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(DoodleTheme.Colors.surfaceButter, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(DoodleTheme.Colors.orange, lineWidth: 1.5)
                            )

                        Button {
                            stopDemoShortcutRecording()
                        } label: {
                            Text("Cancel")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.75))
                                .underline()
                        }
                        .buttonStyle(.plain)
                    } else {
                        ShortcutPartsKeycapsView(
                            parts: appState.primaryHotkeyBinding.displayParts,
                            fontSize: 12.5,
                            height: 28
                        )

                        Menu {
                            ForEach(HotkeyPreset.all) { preset in
                                Button {
                                    appState.updatePrimaryHotkey(preset.binding)
                                } label: {
                                    HStack {
                                        Text("\(preset.binding.displayString) — \(preset.note)")
                                        if preset.binding == appState.primaryHotkeyBinding {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                            Divider()
                            Button {
                                startDemoShortcutRecording()
                            } label: {
                                Label("Record custom shortcut…", systemImage: "keyboard")
                            }
                        } label: {
                            Text("Change")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.75))
                                .underline()
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }

                if let validationMessage = appState.hotkeyValidationMessage {
                    Text(validationMessage)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.coral)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let failure = modelFailureMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DoodleTheme.Colors.coral)
                    Text("Download stopped: \(failure)")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)
                    Spacer()
                    DoodleCompactButton(
                        title: "Retry",
                        symbol: "arrow.clockwise",
                        accent: DoodleTheme.Colors.paperBright,
                        height: 24
                    ) {
                        retryModelDownload()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(DoodleTheme.Colors.surfaceCoral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private var demoInstructionSentence: some View {
        HStack(spacing: 5) {
            litPhrase("1. Click a text box", active: demoActivePhrase == 0)
            Text("·")
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.32))
            litPhrase(
                demoChapter == .hold ? "2. Hold & speak" : "2. Press & speak",
                active: demoActivePhrase == 1
            )
            Text("·")
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.32))
            litPhrase(
                demoChapter == .hold ? "3. Release to paste!" : "3. Press again to paste!",
                active: demoActivePhrase == 2
            )
        }
        .font(.system(size: 12.5, weight: .bold, design: .rounded))
        .animation(.easeInOut(duration: 0.2), value: demoActivePhrase)
    }

    private func litPhrase(_ text: String, active: Bool) -> some View {
        Text(text)
            .foregroundStyle(active ? DoodleTheme.Colors.ink : DoodleTheme.Colors.ink.opacity(0.45))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                active ? DoodleTheme.Colors.surfaceButter : Color.clear,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(active ? DoodleTheme.Colors.ink.opacity(0.55) : Color.clear, lineWidth: 1.2)
            )
    }

    private var demoLaptopMockup: some View {
        VStack(spacing: 0) {
            // Laptop lid
            VStack(spacing: 0) {
                Circle()
                    .fill(DoodleTheme.Colors.paperWarm.opacity(0.45))
                    .frame(width: 5, height: 5)
                    .padding(.vertical, 5)

                // Screen canvas
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [DoodleTheme.Colors.surfaceBlue, DoodleTheme.Colors.paper],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    VStack(spacing: 0) {
                        // Mini macOS menu bar
                        HStack(spacing: 8) {
                            HStack(spacing: 4) {
                                Circle().fill(DoodleTheme.Colors.ink.opacity(0.35)).frame(width: 5, height: 5)
                                RoundedRectangle(cornerRadius: 2).fill(DoodleTheme.Colors.ink.opacity(0.22)).frame(width: 28, height: 4)
                                RoundedRectangle(cornerRadius: 2).fill(DoodleTheme.Colors.ink.opacity(0.14)).frame(width: 22, height: 4)
                            }
                            Spacer()
                            Image(systemName: "waveform")
                                .font(.system(size: 9.5, weight: .black))
                                .foregroundStyle(
                                    demoPillPhase == .listening
                                        ? DoodleTheme.Colors.coral
                                        : (demoPillPhase == .processing ? HushTheme.brandAccent : DoodleTheme.Colors.ink.opacity(0.75))
                                )
                            Text("9:41")
                                .font(.system(size: 8.5, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.6))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 18)
                        .background(DoodleTheme.Colors.paperBright.opacity(0.86))

                        Spacer(minLength: 10)

                        // Mini app window
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 5) {
                                Circle().fill(DoodleTheme.Colors.coral).frame(width: 6, height: 6)
                                Circle().fill(DoodleTheme.Colors.yellow).frame(width: 6, height: 6)
                                Circle().fill(DoodleTheme.Colors.mint).frame(width: 6, height: 6)
                                Spacer()
                                Text(demoChapter == .hold ? "Messages" : "Notes")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.6))
                                Spacer()
                                Color.clear.frame(width: 28, height: 6)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 22)
                            .background(DoodleTheme.Colors.paperWarm)

                            VStack(alignment: .leading, spacing: 8) {
                                if demoChapter == .hold {
                                    Text("Hey, are we still on for coffee?")
                                        .font(.system(size: 11, weight: .medium, design: .rounded))
                                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.82))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                } else {
                                    Text("Quick note")
                                        .font(.system(size: 11.5, weight: .black, design: .rounded))
                                        .foregroundStyle(DoodleTheme.Colors.ink)
                                }

                                // Simulated target text box
                                HStack(alignment: .center, spacing: 2) {
                                    if demoText.isEmpty {
                                        Text(demoFieldFocused ? "" : "Click here to type…")
                                            .font(.system(size: 11, weight: .medium, design: .rounded))
                                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.32))
                                    } else {
                                        Text(demoText)
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .foregroundStyle(DoodleTheme.Colors.ink)
                                            .scaleEffect(demoLanded ? 1.0 : 0.96, anchor: .leading)
                                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
                                    }

                                    if demoFieldFocused {
                                        Rectangle()
                                            .fill(DoodleTheme.Colors.ink)
                                            .frame(width: 1.5, height: 13)
                                    }

                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .frame(minHeight: 34, alignment: .leading)
                                .background(DoodleTheme.Colors.paperBright, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(
                                            demoFieldFocused ? HushTheme.brandAccent : DoodleTheme.Colors.ink.opacity(0.22),
                                            lineWidth: demoFieldFocused ? 1.6 : 1.0
                                        )
                                )
                            }
                            .padding(12)
                        }
                        .frame(maxWidth: 310)
                        .background(DoodleTheme.Colors.paperBright, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(DoodleTheme.Colors.ink.opacity(0.72), lineWidth: 1.4)
                        )
                        .shadow(color: DoodleTheme.Colors.ink.opacity(0.08), radius: 8, x: 0, y: 4)

                        Spacer(minLength: 10)

                        // Bottom bar inside screen: animated floating pill & animated keycaps
                        HStack(spacing: 14) {
                            demoKeycapCluster(pressed: demoKeysPressed)
                            Spacer()
                            demoFloatingPill
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 12)
                        .frame(height: 48)
                    }

                    // Animated pointer arrow
                    demoPointerOverlay
                }
                .frame(maxWidth: 480)
                .frame(minHeight: 200, maxHeight: 222)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 9)
                .padding(.bottom, 9)
            }
            .background(DoodleTheme.Colors.ink, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            // Laptop base
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(DoodleTheme.Colors.paperWarm)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink.opacity(0.86), lineWidth: DoodleTheme.Stroke.standard)
                    )
                Capsule()
                    .fill(DoodleTheme.Colors.ink.opacity(0.2))
                    .frame(width: 68, height: 4)
                    .offset(y: -3)
            }
            .frame(maxWidth: 536)
            .frame(height: 12)
        }
        .shadow(color: DoodleTheme.Colors.ink.opacity(0.08), radius: 8, x: 0, y: 4)
    }

    private func demoKeycapCluster(pressed: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(appState.primaryHotkeyBinding.displayParts.enumerated()), id: \.offset) { _, part in
                Text(part)
                    .font(.system(size: 11, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .padding(.horizontal, part.count > 2 ? 9 : 7)
                    .frame(minWidth: 26, minHeight: 26)
                    .background(
                        pressed ? DoodleTheme.Colors.yellow : DoodleTheme.Colors.paperBright,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink, lineWidth: 1.4)
                    )
                    .offset(y: pressed ? 2 : 0)
                    .shadow(color: DoodleTheme.Colors.ink.opacity(pressed ? 0.0 : 0.22), radius: 0, x: 0, y: pressed ? 0 : 2)
            }
        }
        .animation(.spring(response: 0.16, dampingFraction: 0.72), value: pressed)
    }

    private var demoFloatingPill: some View {
        Group {
            switch demoPillPhase {
            case .hidden:
                Color.clear.frame(width: 120, height: 34)
            case .listening:
                HStack(spacing: 7) {
                    Circle()
                        .fill(DoodleTheme.Colors.coral)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(DoodleTheme.Colors.ink, lineWidth: 1))
                    HStack(spacing: 3) {
                        ForEach(0..<7, id: \.self) { idx in
                            let h = demoWaveformHeight(index: idx, phase: demoBarPhase)
                            Capsule()
                                .fill(idx.isMultiple(of: 2) ? DoodleTheme.Colors.coral : DoodleTheme.Colors.yellow)
                                .frame(width: 3.5, height: h)
                        }
                    }
                    .frame(height: 18)
                    Text("0:02")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DoodleTheme.Colors.ink)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(DoodleTheme.Colors.paperBright, in: Capsule())
                .overlay(Capsule().stroke(DoodleTheme.Colors.ink, lineWidth: 1.6))
                .shadow(color: DoodleTheme.Colors.ink.opacity(0.14), radius: 6, x: 0, y: 3)
                .transition(.scale(scale: 0.88).combined(with: .opacity))
            case .processing:
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Finishing…")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(DoodleTheme.Colors.paperBright, in: Capsule())
                .overlay(Capsule().stroke(DoodleTheme.Colors.ink, lineWidth: 1.6))
                .shadow(color: DoodleTheme.Colors.ink.opacity(0.14), radius: 6, x: 0, y: 3)
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            case .pasted:
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(DoodleTheme.Colors.mint)
                            .frame(width: 17, height: 17)
                            .overlay(Circle().stroke(DoodleTheme.Colors.ink, lineWidth: 1.2))
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .black))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                    }
                    Text("Pasted!")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(DoodleTheme.Colors.surfaceSage, in: Capsule())
                .overlay(Capsule().stroke(DoodleTheme.Colors.ink, lineWidth: 1.6))
                .shadow(color: DoodleTheme.Colors.ink.opacity(0.14), radius: 6, x: 0, y: 3)
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: demoPillPhase)
    }

    private var demoPointerOverlay: some View {
        let position: CGPoint = switch demoPointer {
        case .rest: CGPoint(x: 365, y: 178)
        case .field: CGPoint(x: 205, y: 120)
        case .hidden: CGPoint(x: 205, y: 120)
        }

        return ZStack {
            if demoClickPulse > 0 {
                Circle()
                    .stroke(DoodleTheme.Colors.coral.opacity(0.65), lineWidth: 2)
                    .frame(width: 24, height: 24)
                    .position(x: 205, y: 118)
                    .id(demoClickPulse)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }

            Image(systemName: "cursorarrow")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DoodleTheme.Colors.ink)
                .shadow(color: .white, radius: 1.5, x: 0, y: 0)
                .position(position)
                .opacity(demoPointer == .hidden ? 0 : 1)
                .animation(.easeInOut(duration: 0.55), value: demoPointer)
        }
        .allowsHitTesting(false)
    }

    private func demoWaveformHeight(index: Int, phase: Int) -> CGFloat {
        let base: [CGFloat] = [5, 9, 14, 17, 13, 10, 6]
        let shifted = base[(index + phase) % base.count]
        return max(4, shifted)
    }

    // MARK: - Step 5: Try It Sandbox

    private var tryItStep: some View {
        let phrase = Self.samplePhrases[samplePhraseIndex % Self.samplePhrases.count]

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Try it for real")
                    .font(.system(size: 24, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                HStack(spacing: 5) {
                    Text("Click inside the note below, press")
                    ShortcutPartsKeycapsView(
                        parts: appState.primaryHotkeyBinding.displayParts,
                        fontSize: 10.5,
                        height: 20
                    )
                    Text(appState.shortcutActivationMode == .hold ? "while speaking." : "to start and stop.")
                }
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.66))
            }

            if isDownloadingModel || isVerifyingModel {
                DoodlePanel(background: DoodleTheme.Colors.surfaceButter, cornerRadius: DoodleTheme.Radius.card, padding: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(isVerifyingModel ? "Verifying \(displayedModel?.technicalName ?? "model")…" : "Downloading \(displayedModel?.technicalName ?? "speech model") in the background…")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                            Spacer()
                            if !isVerifyingModel {
                                Text("\(Int((modelDownloadProgress * 100).rounded()))%")
                                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(DoodleTheme.Colors.ink)
                            }
                            changeModelInlineButton
                        }
                        ProgressView(value: isVerifyingModel ? 1.0 : modelDownloadProgress, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(HushTheme.brandAccent)
                    }
                }
            } else if let failure = modelFailureMessage {
                DoodlePanel(background: DoodleTheme.Colors.surfaceCoral, cornerRadius: DoodleTheme.Radius.card, padding: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DoodleTheme.Colors.coral)
                        Text("Download failed: \(failure)")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(3)
                        Spacer()
                        changeModelInlineButton
                        DoodleCompactButton(
                            title: "Retry",
                            symbol: "arrow.clockwise",
                            accent: DoodleTheme.Colors.paperBright,
                            height: 26
                        ) {
                            retryModelDownload()
                        }
                    }
                }
            }

            // Celebration banner on successful dictation
            if didDictateInSandbox {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(DoodleTheme.Colors.mint)
                            .frame(width: 28, height: 28)
                            .overlay(Circle().stroke(DoodleTheme.Colors.ink, lineWidth: 1.4))
                        Image(systemName: "sparkles")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                    }
                    .scaleEffect(tryItCelebrationPop ? 1.18 : 1.0)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Nice! Your voice typing works!")
                            .font(.system(size: 13.5, weight: .black, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                        Text(
                            copiedOnlyDictationText != nil
                                ? "Captured \(sandboxWordCount) \(sandboxWordCount == 1 ? "word" : "words") to your clipboard. Press ⌘V inside the note or hit Finish."
                                : "Dictated \(sandboxWordCount) \(sandboxWordCount == 1 ? "word" : "words") straight into the note."
                        )
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                    }

                    Spacer()

                    if let copiedText = copiedOnlyDictationText {
                        DoodleCompactButton(
                            title: "Paste Here",
                            symbol: "doc.on.clipboard",
                            accent: DoodleTheme.Colors.paperBright,
                            height: 26
                        ) {
                            testTranscript = copiedText
                            copiedOnlyDictationText = nil
                            isTestFieldFocused = true
                        }
                    } else {
                        DoodleCompactButton(
                            title: "Clear",
                            accent: DoodleTheme.Colors.paperBright,
                            height: 26
                        ) {
                            testTranscript = ""
                            tryItInitialDictationID = appState.lastDictation?.id
                            isTestFieldFocused = true
                        }
                    }
                }
                .padding(12)
                .background(DoodleTheme.Colors.surfaceSage, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(HushTheme.brandAccent, lineWidth: DoodleTheme.Stroke.thin)
                )
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }

            // Sandbox Notes card
            DoodlePanel(background: DoodleTheme.Colors.paperBright, cornerRadius: DoodleTheme.Radius.card, padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    // Window header
                    HStack(spacing: 6) {
                        Circle().fill(DoodleTheme.Colors.coral).frame(width: 8, height: 8)
                        Circle().fill(DoodleTheme.Colors.yellow).frame(width: 8, height: 8)
                        Circle().fill(DoodleTheme.Colors.mint).frame(width: 8, height: 8)
                        Text("Practice Note")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                            .padding(.leading, 4)

                        Spacer()

                        sandboxStatusBadge
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(DoodleTheme.Colors.paperWarm)

                    VStack(alignment: .leading, spacing: 10) {
                        // Suggested sample phrase
                        HStack(spacing: 8) {
                            Image(systemName: "quote.opening")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(HushTheme.brandAccent)
                            Text("Try saying: “\(phrase)”")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.75))
                                .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(3)
                            Spacer()
                            Button {
                                samplePhraseIndex = (samplePhraseIndex + 1) % Self.samplePhrases.count
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.5))
                            }
                            .buttonStyle(.plain)
                            .help("Another phrase")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(DoodleTheme.Colors.paperWarm.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        // Editable text area
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $testTranscript)
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                                .scrollContentBackground(.hidden)
                                .focused($isTestFieldFocused)

                            if testTranscript.isEmpty {
                                Text("Click here and press \(appState.primaryHotkeyBinding.displayString) to dictate…")
                                    .font(.system(size: 14, weight: .medium, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.36))
                                    // Match NSTextView's default 5pt horizontal textContainerInset so placeholder aligns with the blinking cursor.
                                    .padding(.leading, 5)
                                    .padding(.top, 0)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(minHeight: 110, maxHeight: 135)
                        .padding(8)
                        .background(DoodleTheme.Colors.paperBright, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(
                                    isTestFieldFocused ? HushTheme.brandAccent : DoodleTheme.Colors.ink.opacity(0.22),
                                    lineWidth: isTestFieldFocused ? 1.75 : 1.1
                                )
                        )

                        // Live microphone meter row
                        HStack(spacing: 10) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(
                                    (isMicCheckRunning || isCoordinatorListening)
                                        ? HushTheme.brandAccent
                                        : DoodleTheme.Colors.ink.opacity(0.45)
                                )

                            GeometryReader { geo in
                                let rms = appState.audioCaptureService.currentRMS
                                let active = isMicCheckRunning || isCoordinatorListening
                                let level = active ? min(1.0, max(0.0, Double(rms * 9.0))) : 0
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(DoodleTheme.Colors.ink.opacity(0.1))
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: [HushTheme.brandAccent, DoodleTheme.Colors.yellow],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .frame(width: max(0, geo.size.width * level))
                                        .animation(.easeOut(duration: 0.08), value: level)
                                }
                            }
                            .frame(height: 8)

                            if appState.audioCaptureService.availableInputDevices.count > 1 {
                                Menu {
                                    Button {
                                        appState.selectedInputDeviceUID = nil
                                    } label: {
                                        HStack {
                                            Text("System Default")
                                            if appState.selectedInputDeviceUID == nil {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                    Divider()
                                    ForEach(appState.audioCaptureService.availableInputDevices) { device in
                                        Button {
                                            appState.selectedInputDeviceUID = device.uid
                                        } label: {
                                            HStack {
                                                Text(device.name)
                                                if appState.selectedInputDeviceUID == device.uid {
                                                    Image(systemName: "checkmark")
                                                }
                                            }
                                        }
                                    }
                                } label: {
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                                        .frame(width: 24, height: 24)
                                        .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .help("Choose microphone")
                            }

                            DoodleCompactButton(
                                title: isMicCheckRunning ? "Stop Check" : "Test Mic",
                                accent: isMicCheckRunning ? DoodleTheme.Colors.surfaceCoral : DoodleTheme.Colors.paperWarm,
                                height: 26
                            ) {
                                toggleMicCheck()
                            }
                        }
                    }
                    .padding(14)
                }
                .clipShape(RoundedRectangle(cornerRadius: DoodleTheme.Radius.card, style: .continuous))
            }

            HStack {
                Spacer()
                HStack(spacing: 5) {
                    Text("Using \(activeModel?.technicalName ?? "speech model") ·")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.55))
                    changeModelInlineButton
                }
                Spacer()
            }
        }
    }

    private var isCoordinatorListening: Bool {
        if case .listening = appState.dictationCoordinator.state {
            return true
        }
        return false
    }

    @ViewBuilder
    private var sandboxStatusBadge: some View {
        switch appState.dictationCoordinator.state {
        case .listening:
            StatusPill(label: "Listening…", color: DoodleTheme.Colors.coral, isPulsing: true)
        case .arming:
            StatusPill(label: "Starting…", color: DoodleTheme.Colors.yellow, isPulsing: true)
        case .processing, .inserting:
            StatusPill(label: "Transcribing…", color: DoodleTheme.Colors.yellow, isPulsing: true)
        default:
            if isDownloadingModel || isVerifyingModel {
                StatusPill(label: "Downloading…", color: DoodleTheme.Colors.yellow)
            } else if isSelectedModelInstalled {
                StatusPill(label: "Ready", color: DoodleTheme.Colors.mint)
            } else {
                StatusPill(label: "Model needed", color: DoodleTheme.Colors.coral)
            }
        }
    }

    private var changeModelInlineButton: some View {
        Button("Change model") {
            navigate(to: .model, forward: false)
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .bold, design: .rounded))
        .foregroundStyle(DoodleTheme.Colors.blue)
        .underline()
    }

    // MARK: - Step 6: All Set

    private var doneStep: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(DoodleTheme.Colors.surfaceSage)
                        .frame(width: 72, height: 72)
                        .overlay(
                            Circle()
                                .stroke(DoodleTheme.Colors.ink.opacity(0.84), lineWidth: DoodleTheme.Stroke.standard)
                        )
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 38, weight: .bold))
                        .foregroundStyle(HushTheme.brandAccent)
                }
                .padding(.top, 4)

                Text("You're all set!")
                    .font(.system(size: 27, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)

                HStack(spacing: 6) {
                    Text("Hush lives in your menu bar. Press")
                    ShortcutPartsKeycapsView(
                        parts: appState.primaryHotkeyBinding.displayParts,
                        fontSize: 11.5,
                        height: 22
                    )
                    Text("anytime.")
                }
                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
            }

            // Miniature menu-bar indicator pointing down to the summary card
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Spacer()
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(DoodleTheme.Colors.surfaceSage)
                            .frame(width: 30, height: 22)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(HushTheme.brandAccent, lineWidth: 1.4)
                            )
                        Image(systemName: "waveform")
                            .font(.system(size: 11, weight: .black))
                            .foregroundStyle(DoodleTheme.Colors.ink)
                    }
                    Text("Menu bar")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.55))
                    Spacer()
                }
                .padding(.bottom, 5)

                DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 18) {
                    VStack(spacing: 12) {
                        // Model summary row
                        HStack(spacing: 12) {
                            iconTile(symbol: "cpu.fill", color: HushTheme.brandAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("Speech model")
                                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                        .foregroundStyle(DoodleTheme.Colors.ink)
                                    if isDownloadingModel {
                                        Text("\(Int((modelDownloadProgress * 100).rounded()))%")
                                            .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                                            .foregroundStyle(HushTheme.brandAccent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(DoodleTheme.Colors.surfaceSage, in: Capsule())
                                    } else if isSelectedModelInstalled {
                                        Text("Ready")
                                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                            .foregroundStyle(HushTheme.brandAccent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(DoodleTheme.Colors.surfaceSage, in: Capsule())
                                    }
                                }
                                Text("\(activeModel?.technicalName ?? appState.selectedModelID) · \(activeModel?.languagesSummary ?? "Local")")
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.62))
                            }
                            Spacer()
                            DoodleCompactButton(
                                title: "Change",
                                accent: DoodleTheme.Colors.paperWarm,
                                height: 28
                            ) {
                                returnToDone = true
                                navigate(to: .model, forward: false)
                            }
                        }

                        DoodleRowDivider()

                        // Shortcut & mode summary row
                        HStack(spacing: 12) {
                            iconTile(symbol: "keyboard", color: DoodleTheme.Colors.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Shortcut & mode")
                                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink)
                                Text(appState.shortcutActivationMode.displayName)
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.62))
                            }
                            Spacer()
                            if isRecordingDemoShortcut {
                                Text("Press keys… (Esc to cancel)")
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink)
                                    .padding(.horizontal, 9)
                                    .frame(height: 26)
                                    .background(DoodleTheme.Colors.surfaceButter, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(DoodleTheme.Colors.orange, lineWidth: 1.5)
                                    )

                                Button("Cancel") {
                                    stopDemoShortcutRecording()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.75))
                                .underline()
                            } else {
                                ShortcutPartsKeycapsView(
                                    parts: appState.primaryHotkeyBinding.displayParts,
                                    fontSize: 11,
                                    height: 24
                                )
                                Menu {
                                    Section("Activation Mode") {
                                        ForEach(ShortcutActivationPreference.allCases) { mode in
                                            Button {
                                                appState.shortcutActivationMode = mode
                                            } label: {
                                                HStack {
                                                    Text(mode.displayName)
                                                    if appState.shortcutActivationMode == mode {
                                                        Image(systemName: "checkmark")
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    Section("Shortcut Preset") {
                                        ForEach(HotkeyPreset.all) { preset in
                                            Button {
                                                appState.updatePrimaryHotkey(preset.binding)
                                            } label: {
                                                HStack {
                                                    Text(preset.binding.displayString)
                                                    if preset.binding == appState.primaryHotkeyBinding {
                                                        Image(systemName: "checkmark")
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    Divider()
                                    Button {
                                        startDemoShortcutRecording()
                                    } label: {
                                        Label("Record custom shortcut…", systemImage: "keyboard")
                                    }
                                } label: {
                                    Text("Edit")
                                        .font(.system(size: 12, weight: .bold, design: .rounded))
                                        .foregroundStyle(DoodleTheme.Colors.ink)
                                        .padding(.horizontal, 10)
                                        .frame(height: 28)
                                        .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .stroke(DoodleTheme.Colors.ink.opacity(0.18), lineWidth: DoodleTheme.Stroke.hairline)
                                        )
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                        }

                        DoodleRowDivider()

                        // Open at login toggle
                        DoodleToggleRow(
                            title: "Open Hush at Login",
                            subtitle: "Keep your dictation shortcut ready right after restarting your Mac.",
                            isOn: $openAtLoginDraft,
                            accent: HushTheme.brandAccent
                        )
                    }
                }
            }
        }
    }

    // MARK: - Download Status Bar (Footer)

    @ViewBuilder
    private var downloadStatusBar: some View {
        if isDownloadingModel || isVerifyingModel {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .stroke(DoodleTheme.Colors.ink.opacity(0.14), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: isVerifyingModel ? 1.0 : max(0.05, modelDownloadProgress))
                        .stroke(HushTheme.brandAccent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 0) {
                    Text(isVerifyingModel ? "Checking \(displayedModel?.technicalName ?? "model")…" : "Downloading \(displayedModel?.technicalName ?? "model")")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)
                    Text(isVerifyingModel ? "Verifying integrity" : "\(Int((modelDownloadProgress * 100).rounded()))% complete")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.58))
                }
            }
        } else if modelFailureMessage != nil {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(DoodleTheme.Colors.coral)
                Text("Download paused")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.coral)
            }
        } else if sawDownloadActive && isDisplayedModelInstalled {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(HushTheme.brandAccent)
                Text("\(displayedModel?.technicalName ?? "Model") ready")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(HushTheme.brandAccent)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Reusable Subviews

    private func iconTile(symbol: String, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(color)
            .frame(width: 34, height: 34)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func featureRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            iconTile(symbol: icon, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                Text(detail)
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
            }
            Spacer()
        }
    }

    private func modelAttributeChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.55))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.7))
        }
    }

    private func radioDot(selected: Bool) -> some View {
        ZStack {
            Circle()
                .stroke(selected ? HushTheme.brandAccent : DoodleTheme.Colors.ink.opacity(0.32), lineWidth: 1.8)
                .frame(width: 16, height: 16)
            if selected {
                Circle()
                    .fill(HushTheme.brandAccent)
                    .frame(width: 8, height: 8)
            }
        }
    }

    private func permissionCard(
        icon: String,
        color: Color,
        title: String,
        detail: String,
        status: PermissionRowStatus,
        isHighlightedNext: Bool,
        actionTitle: String,
        onAction: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        let bg: Color = switch status {
        case .granted: DoodleTheme.Colors.surfaceSage
        case .waiting: DoodleTheme.Colors.surfaceButter
        case .needed: DoodleTheme.Colors.paperBright
        }

        return DoodlePanel(background: bg, cornerRadius: DoodleTheme.Radius.card, padding: 16) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(status == .granted ? HushTheme.brandAccent : color)
                    .frame(width: 40, height: 40)
                    .background(
                        (status == .granted ? HushTheme.brandAccent : color).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                    Text(detail)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 10)

                switch status {
                case .granted:
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Allowed")
                    }
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(HushTheme.brandAccent)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                case .waiting:
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        DoodleCompactButton(
                            title: "Open Settings",
                            accent: DoodleTheme.Colors.paperBright,
                            height: 28,
                            action: onOpenSettings
                        )
                    }
                case .needed:
                    DoodleCompactButton(
                        title: actionTitle,
                        accent: isHighlightedNext ? DoodleTheme.Colors.surfaceButter : DoodleTheme.Colors.paperWarm,
                        height: 31,
                        showsStrongBorder: isHighlightedNext,
                        action: onAction
                    )
                }
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: status)
    }

    // MARK: - Lifecycle & Step Actions

    private func handleOnAppear() {
        appState.refreshPermissionsAndHotkey()
        appState.audioCaptureService.refreshInputDevices()
        openAtLoginDraft = appState.openAtLogin

        // Restore persisted step safely.
        let savedStep = Step(rawValue: appState.onboardingStepIndex) ?? .welcome
        currentStep = savedStep

        // Initialize model draft to current selection or hardware-recommended pick.
        if supportedModels.contains(where: { $0.id == appState.selectedModelID }) {
            draftModelID = appState.selectedModelID
        } else {
            draftModelID = recommendedModel?.id ?? appState.selectedModelID
        }
        if appState.downloadingModelID != nil {
            sawDownloadActive = true
            lastStartedDownloadModelID = appState.downloadingModelID
        }

        demoChapter = appState.shortcutActivationMode == .hold ? .hold : .toggle
        bothGrantedInitially = bothPermissionsGranted

        activateSideEffects(for: savedStep)
    }

    private func handleStepChange(from oldStep: Step, to newStep: Step) {
        appState.onboardingStepIndex = newStep.rawValue

        if oldStep == .permissions {
            stopPermissionsPolling()
            autoAdvanceTask?.cancel()
            autoAdvanceTask = nil
            isAutoAdvancingFromPermissions = false
        }
        if oldStep == .demo {
            stopDemoLoop()
        }
        if oldStep == .tryIt {
            stopMicCheckIfRunning()
        }

        activateSideEffects(for: newStep)
    }

    private func activateSideEffects(for step: Step) {
        switch step {
        case .permissions:
            bothGrantedInitially = bothPermissionsGranted
            appState.refreshPermissionsAndHotkey()
            if !bothPermissionsGranted {
                startPermissionsPolling()
            }
        case .demo:
            demoChapter = appState.shortcutActivationMode == .hold ? .hold : .toggle
            startDemoLoop(mode: demoChapter)
        case .tryIt:
            tryItInitialDictationID = appState.lastDictation?.id
            copiedOnlyDictationText = nil
            appState.audioCaptureService.refreshInputDevices()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                guard currentStep == .tryIt else { return }
                isTestFieldFocused = true
            }
        case .done:
            openAtLoginDraft = appState.openAtLogin
        default:
            break
        }
    }

    private func navigate(to step: Step, forward: Bool) {
        isMovingForward = forward
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            currentStep = step
        }
    }

    private func handleBack() {
        autoAdvanceTask?.cancel()
        isAutoAdvancingFromPermissions = false

        if returnToDone && currentStep == .model {
            returnToDone = false
            navigate(to: .done, forward: false)
            return
        }

        if let prev = Step(rawValue: currentStep.rawValue - 1) {
            navigate(to: prev, forward: false)
        }
    }

    private func finishOnboarding() {
        cancelAllBackgroundTasks()
        if openAtLoginDraft != appState.openAtLogin {
            _ = appState.setOpenAtLogin(openAtLoginDraft)
        }
        appState.completeOnboarding()
    }

    private func cancelAllBackgroundTasks() {
        stopDemoShortcutRecording()
        stopPermissionsPolling()
        stopDemoLoop()
        stopMicCheckIfRunning()
        autoAdvanceTask?.cancel()
        autoAdvanceTask = nil
    }

    // MARK: - Inline Shortcut Recording

    private func startDemoShortcutRecording() {
        stopDemoShortcutRecording()
        isRecordingDemoShortcut = true
        demoShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            let modifiers = HotkeyModifiers.from(event.modifierFlags)
            // Always allow standard window close / quit shortcuts through while recording.
            if modifiers.contains(.command),
               !modifiers.contains(.control),
               !modifiers.contains(.option),
               !modifiers.contains(.shift),
               (keyCode == UInt16(kVK_ANSI_W) || keyCode == UInt16(kVK_ANSI_Q)) {
                MainActor.assumeIsolated {
                    stopDemoShortcutRecording()
                }
                return event
            }
            MainActor.assumeIsolated {
                if keyCode == UInt16(kVK_Escape) {
                    stopDemoShortcutRecording()
                } else {
                    let binding = HotkeyBinding(keyCode: keyCode, modifiers: modifiers)
                    if appState.updatePrimaryHotkey(binding) {
                        stopDemoShortcutRecording()
                    }
                }
            }
            return nil
        }
    }

    private func stopDemoShortcutRecording() {
        if let monitor = demoShortcutMonitor {
            NSEvent.removeMonitor(monitor)
            demoShortcutMonitor = nil
        }
        isRecordingDemoShortcut = false
    }

    // MARK: - Permissions Helpers

    private func requestMicrophoneAccess() {
        let status = appState.permissionsService.microphoneStatus
        if status == .denied || status == .restricted || micRequestedOnce {
            micWaiting = true
            appState.permissionsService.openMicrophoneSystemSettings()
            startPermissionsPolling()
            return
        }
        micRequestedOnce = true
        micWaiting = true
        startPermissionsPolling()
        Task { @MainActor in
            _ = await appState.permissionsService.requestMicrophonePermission()
            appState.refreshPermissionsAndHotkey()
            if appState.permissionsService.isMicrophoneAuthorized {
                micWaiting = false
                checkAutoAdvanceAfterGrant()
            } else if appState.permissionsService.microphoneStatus == .denied {
                micWaiting = true
            } else {
                micWaiting = false
            }
        }
    }

    private func requestAccessibilityAccess() {
        accessibilityWaiting = true
        appState.permissionsService.requestAccessibilityAccess()
        appState.refreshPermissionsAndHotkey()
        if appState.permissionsService.isAccessibilityTrusted {
            accessibilityWaiting = false
            accessibilityGrantedDuringSession = true
            checkAutoAdvanceAfterGrant()
        } else {
            startPermissionsPolling()
        }
    }

    private func startPermissionsPolling() {
        guard permissionsPollTask == nil else { return }
        permissionsPollTask = Task { @MainActor in
            while !Task.isCancelled && currentStep == .permissions {
                do {
                    try await Task.sleep(for: .milliseconds(900))
                } catch {
                    break
                }
                guard !Task.isCancelled, currentStep == .permissions else { break }

                let wasAccGranted = appState.permissionsService.isAccessibilityTrusted
                let wasMicGranted = appState.permissionsService.isMicrophoneAuthorized
                appState.refreshPermissionsAndHotkey()
                let isAccGranted = appState.permissionsService.isAccessibilityTrusted
                let isMicGranted = appState.permissionsService.isMicrophoneAuthorized

                if isMicGranted {
                    micWaiting = false
                }
                if isAccGranted {
                    accessibilityWaiting = false
                    if !wasAccGranted {
                        accessibilityGrantedDuringSession = true
                    }
                }

                if isMicGranted && isAccGranted && (!wasMicGranted || !wasAccGranted) {
                    checkAutoAdvanceAfterGrant()
                    break
                } else if isMicGranted && isAccGranted {
                    break
                }
            }
            permissionsPollTask = nil
        }
    }

    private func stopPermissionsPolling() {
        permissionsPollTask?.cancel()
        permissionsPollTask = nil
    }

    private func checkAutoAdvanceAfterGrant() {
        guard currentStep == .permissions,
              bothPermissionsGranted,
              !bothGrantedInitially,
              autoAdvanceTask == nil else {
            return
        }
        isAutoAdvancingFromPermissions = true
        autoAdvanceTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(1150))
            } catch {
                return
            }
            guard !Task.isCancelled, currentStep == .permissions, bothPermissionsGranted else { return }
            isAutoAdvancingFromPermissions = false
            autoAdvanceTask = nil
            navigate(to: .model, forward: true)
        }
    }

    // MARK: - Model Helpers

    private func selectDraftModel(_ id: String, fromFullCatalog: Bool) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
            draftModelID = id
            if fromFullCatalog && !curatedModelPicks.contains(where: { $0.id == id }) {
                extraCatalogModelID = id
            }
        }
    }

    private func confirmModelChoice() {
        let modelID = activeModelID
        let alreadyInstalled = appState.installedModelIDs.contains(modelID)
        let alreadyDownloading = appState.downloadingModelID == modelID

        if alreadyInstalled {
            Task { @MainActor in
                await appState.selectAndLoadModel(modelID)
            }
        } else if !alreadyDownloading {
            startModelDownload(modelID)
        }

        if returnToDone {
            returnToDone = false
            navigate(to: .done, forward: true)
        } else {
            navigate(to: .demo, forward: true)
        }
    }

    private func startModelDownload(_ modelID: String) {
        lastStartedDownloadModelID = modelID
        sawDownloadActive = true
        Task { @MainActor in
            await appState.selectAndLoadModel(modelID)
            await appState.installModel(modelID)
        }
    }

    private func retryModelDownload() {
        startModelDownload(displayedModelID)
    }

    // MARK: - Demo Animation Loop

    private func startDemoLoop(mode: DemoMode) {
        stopDemoLoop()
        demoChapter = mode
        resetDemoVisuals()

        demoLoopTask = Task { @MainActor in
            var activeMode = mode
            while !Task.isCancelled && currentStep == .demo {
                demoChapter = activeMode
                resetDemoVisuals()

                if !(await demoSleep(ms: 350)) { break }
                demoPointer = .field
                if !(await demoSleep(ms: 680)) { break }

                demoFieldFocused = true
                withAnimation(.easeOut(duration: 0.28)) {
                    demoClickPulse += 1
                }
                if !(await demoSleep(ms: 380)) { break }
                demoClickPulse = 0

                if !(await demoSleep(ms: 420)) { break }
                demoPointer = .hidden
                demoKeysPressed = true
                demoActivePhrase = 1
                demoPillPhase = .listening

                if activeMode == .toggle {
                    // Quick tap, key lifts while pill keeps listening
                    if !(await demoSleep(ms: 240)) { break }
                    demoKeysPressed = false
                    if !(await demoAnimateWaveform(cycles: 9, stepMs: 220)) { break }
                    // Second tap stops listening
                    demoKeysPressed = true
                    if !(await demoSleep(ms: 220)) { break }
                    demoKeysPressed = false
                } else {
                    // Hold mode keeps key pressed throughout speech
                    if !(await demoAnimateWaveform(cycles: 10, stepMs: 220)) { break }
                    demoKeysPressed = false
                }

                demoActivePhrase = 2
                demoPillPhase = .processing
                if !(await demoSleep(ms: 820)) { break }

                let sampleLine = activeMode == .hold
                    ? "On my way — see you in five!"
                    : "Pick up coffee beans and sourdough."
                withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) {
                    demoText = sampleLine
                    demoLanded = true
                    demoPillPhase = .pasted
                }
                if !(await demoSleep(ms: 1900)) { break }

                activeMode = (activeMode == .toggle) ? .hold : .toggle
            }
        }
    }

    private func demoAnimateWaveform(cycles: Int, stepMs: Int) async -> Bool {
        for i in 0..<cycles {
            guard !Task.isCancelled, currentStep == .demo else { return false }
            withAnimation(.easeInOut(duration: 0.16)) {
                demoBarPhase = i
            }
            if !(await demoSleep(ms: stepMs)) { return false }
        }
        return true
    }

    private func demoSleep(ms: Int) async -> Bool {
        do {
            try await Task.sleep(for: .milliseconds(ms))
            return !Task.isCancelled && currentStep == .demo
        } catch {
            return false
        }
    }

    private func resetDemoVisuals() {
        demoActivePhrase = 0
        demoPointer = .rest
        demoClickPulse = 0
        demoFieldFocused = false
        demoKeysPressed = false
        demoPillPhase = .hidden
        demoText = ""
        demoLanded = false
    }

    private func stopDemoLoop() {
        demoLoopTask?.cancel()
        demoLoopTask = nil
    }

    // MARK: - Mic Check & Celebration Helpers

    private func toggleMicCheck() {
        if isMicCheckRunning {
            stopMicCheckIfRunning()
        } else {
            guard !appState.dictationCoordinator.isBusy else { return }
            do {
                try appState.audioCaptureService.startRecording()
                isMicCheckRunning = true
            } catch {
                isMicCheckRunning = false
            }
        }
    }

    private func stopMicCheckIfRunning() {
        guard isMicCheckRunning else { return }
        appState.audioCaptureService.cancelRecording()
        isMicCheckRunning = false
    }

    private func triggerCelebrationPop() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.52)) {
            tryItCelebrationPop = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(360))
            withAnimation(.spring(response: 0.3, dampingFraction: 0.72)) {
                tryItCelebrationPop = false
            }
        }
    }
}

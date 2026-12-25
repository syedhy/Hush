# Hush — Technical Architecture

**Status:** Implemented v0.1.0 (updated for key divergences from original Phase 0 spec: default `⌥ Space` toggle mode, 50-entry history cap + optional 2-week local `.wav` retention, `isLiveTypingEnabled = false` default, 6-model catalog incl. Phonon 2.5 ANE, and optional macOS 26+ Apple Intelligence cleanup)  
**Target Platform:** macOS `arm64` (Apple Silicon only), deployment target `macOS 14.0` (Sonoma) *(Compact Multilingual & Phonon 2.5 require macOS 15+; Apple Intelligence requires macOS 26+)*  
**Primary Frameworks:** Swift, SwiftUI, AppKit, AVFoundation, Accelerate, CoreML, CoreGraphics, Carbon.HIToolbox, ApplicationServices, CryptoKit, FluidAudio (`e2097ea` / `0.18.7`)

---

## 1. Architectural Principles & System Overview

Hush is designed as a single-process, native macOS application combining **SwiftUI** (Main Window, Onboarding, History, Settings, HUD content) with **AppKit & C/CoreServices** (`NSApplicationDelegate`, `NSStatusItem`, non-activating `NSPanel`, `CGEventTap`, `TISCopyCurrentKeyboardLayoutInputSource`, `AXUIElement`, `NSPasteboard`).

### Key Architectural Tenets
1. **Protocol-Isolated ML & Post-Processing:** All FluidAudio/Parakeet and text-cleanup details stay strictly behind `SpeechEngine` and `TextProcessingEngine` protocols. Swapping models, adding streaming in V2, or testing with deterministic fakes touches zero coordinator or UI code.
2. **In-Process CoreML/ANE Execution (Unlike Handy's Subprocess):** Handy spawns a `--transcribe-worker` subprocess to isolate `ggml-metal` C++ teardown assertions (`libc::_exit`). Hush runs native CoreML (`MLModel`) on Apple Neural Engine (ANE) + CPU via Swift actors, eliminating IPC serialization overhead and dual-binary lifecycle complexity while preserving protocol boundaries should isolation ever be needed later.
3. **Strict Offline & Isolated Storage:** `ModelHub.offlineMode = true` is enforced at startup. FluidAudio's default global download/cache stack is bypassed for fetching; `ModelManager` downloads pinned revisions into `~/Library/Application Support/Hush/Models/` (never sharing `~/Library/Application Support/FluidAudio/Models/`), flags the directory `isExcludedFromBackup = true`, verifies streaming `CryptoKit.SHA256` and `.mlmodelc` structure, and loads via `AsrModels.loadLocal(...)`.
4. **Zero Focus Theft & Ephemeral Audio:** The floating HUD is a true non-activating `NSPanel` (`canBecomeKey = false`), audio capture runs strictly on demand during active dictation in RAM only, and text insertion isolates synthetic `⌘V` via `CGEventSource(stateID: .privateState)` so released modifier keys never corrupt the paste chord.

### High-Level Component Architecture

```mermaid
flowchart LR
    subgraph Input["Global Input & Permissions"]
        HK["HotkeyService (CGEventTap)"]
        PERM["PermissionsService (Mic / AX / ListenEvent)"]
    end

    subgraph Orchestration["Core Orchestration"]
        DC["DictationCoordinator"]
        SET["SettingsStore (UserDefaults)"]
        HIST["HistoryStore (Atomic JSON <= 50 + opt. WAV)"]
    end

    subgraph Pipeline["Audio, Speech & Text Pipeline"]
        AUD["AudioCaptureService (AVAudioEngine + vDSP)"]
        VAD["Silero VAD v6.2.1 (VadManager Pre-Gate & Edge Trim)"]
        SE["SpeechEngine -> FluidAudioSpeechEngine (Parakeet ANE)"]
        TP["TextProcessingEngine -> DeterministicTextProcessor"]
    end

    subgraph Output["Insertion & UI Shell"]
        INS["TextInsertionService (Layout-Aware Cmd+V + NSPasteboard)"]
        HUD["FloatingHUDPanel (Non-Activating NSPanel)"]
        WIN["MainWindow & Settings (SwiftUI Window + NSStatusItem)"]
    end

    MM["ModelManager (URLSession + SHA-256 + Local Store)"]

    HK -->|"Press / Release / Esc"| DC
    PERM -->|"Trust State"| HK
    PERM -->|"Trust State"| INS
    DC <-->|"State & Levels (~30 Hz)"| HUD
    DC -->|"Start / Stop On-Demand"| AUD
    AUD -->|"16 kHz Mono Float32 [Float]"| VAD
    VAD -->|"Gated & Padded PCM"| SE
    SE -->|"Raw Transcript"| TP
    TP -->|"Cleaned Text"| INS
    TP -->|"Entry (Text Only)"| HIST
    MM -->|"Verified .mlmodelc"| SE
    MM -->|"Verified .mlmodelc"| VAD
    SET --> DC
    WIN <--> HIST
    WIN <--> MM
    WIN <--> PERM
    WIN <--> SET
```

---

## 2. Research Synthesis: Snaply UX & Handy Source Lessons

Phase 0 audited Snaply's product documentation/UX and cloned Handy (`v0.10.3`, MIT) to examine production macOS dictation edge cases.

### Adopted Patterns
| Source | Observed Artifact / Behavior | How Hush Adopts / Adapts It |
|---|---|---|
| **Handy** | `TranscriptionCoordinator` (`src-tauri/src/transcription_coordinator.rs`) tracks event `received_at` timestamps, `DEBOUNCE = 30 ms`, `RELEASE_GRACE = 50 ms` | `DictationCoordinator` records monotonic key-event timestamps so `AVAudioEngine` / Bluetooth startup latency never misclassifies quick taps or causes double-triggers. |
| **Handy** | `RecordingReadiness` (`src-tauri/src/managers/audio.rs`) holds `arming` until `CaptureSink::process_chunk` delivers real frames; `last_input_silent` flags all-zero streams | `AudioCaptureService` emits a readiness transition on the first non-empty hardware buffer (protecting AirPods SCO link setup) and flags all-zero streams (`MicrophoneSilent`). |
| **Handy** | `RecordingOverlayPanel` (`src-tauri/src/overlay.rs`) uses `.nonactivatingPanel`, `.borderless`, `canBecomeKey = false`, `.canJoinAllSpaces`, `.fullScreenAuxiliary`, and `OVERLAY_SHOW_GENERATION` | `FloatingHUDPanel` uses native AppKit `NSPanel` with identical non-activating flags and a monotonic `sessionGeneration` token so a fade-out animation never hides a newly started recording. |
| **Handy** | `resolve_command_v_keycode` (`src-tauri/src/input.rs`) queries `TISCopyCurrentKeyboardLayoutInputSource` + `UCKeyTranslate` (`ANSI_V_KEYCODE = 9` fallback) | `TextInsertionService` resolves the active layout's `'v'` virtual keycode on `@MainActor` before posting `⌘V`, ensuring Dvorak/Colemak/international compatibility. |
| **Handy** | `HandyPasteProvider` (`src-tauri/src/paste_tx/macos.rs`) writes `org.nspasteboard.TransientType` / `AutoGeneratedType`, waits ~200 ms after paste, and restores prior items only if `changeCount` matches | `TextInsertionService` eagerly copies all `(PasteboardType, Data)` pairs, attaches transient/auto-generated markers, posts `⌘V` with `.privateState`, waits ~200 ms, and restores only if `pb.changeCount == expectedChangeCount`. |
| **Handy** | `download_http_resumable` (`src-tauri/src/managers/model/download.rs`) resumes `.partial` via HTTP `Range` + `expected_size` + streaming `verify_sha256` before atomic `rename` | `ModelManager` streams into `Models/.staging/` on the same APFS volume with `.partial` + `.etag`, validates size + streaming `CryptoKit.SHA256` + `.mlmodelc` files, and promotes atomically. |
| **Handy** | `NoticeStore` (`src-tauri/src/notices.rs`, `NOTICE_HOLD = 4s`) surfaces non-blocking HUD/menu-bar warnings instead of modal alerts | `DictationCoordinator` surfaces transient errors (*No speech detected*, *Copied to clipboard*, *Secure input active*) via HUD toast + menu-bar banner. |
| **Snaply** | Default **`Right Command`** trigger + **`Esc`** cancel (`docs.snaply.ai/dictation/shortcuts`); **If paste fails** clipboard fallback (`docs.snaply.ai/dictation/clipboard`); **Run System Check** (`docs.snaply.ai/settings/overview`) | Hush adopts `Right Command` default, `Esc` cancel, smart clipboard fallback (*"Copied to clipboard — press ⌘V to paste"*), and an in-app **System Check** diagnostic panel. |

### Explicitly Rejected Patterns
| Source | Rejected Pattern | Technical Rationale for Hush V1 |
|---|---|---|
| **Handy** | `EngineSupervisor` self-spawning `--transcribe-worker` (`engine_supervisor/`) | Needed to bypass `ggml-metal` C++ static destructor crashes; CoreML/ANE Swift actors run cleanly in-process without IPC framing or dual-process TCC friction. |
| **Handy** | `history.db` (SQLite) + saved 16 kHz `.wav` recordings (`managers/history.rs`) | Hush keeps JSON history (`<= 50` non-favorite entries, Favorites preserved) instead of SQLite, and stores optional local 16 kHz `.wav` clips in `~/Library/Application Support/Hush/recordings/` (default retention: **2 weeks**, opt-out via `"Don't save audio"`). |
| **Handy** | `Apple Intelligence` / HTTP LLM post-processing (`apple_intelligence.rs`, `actions.rs`) | Deferred post-V1; `FoundationModels` requires `macOS 26.0+` and introduces latency, guardrails, and prompt-injection risks. |
| **Snaply** | Bundling Meeting Notes, system audio capture, speaker diarization, local 5.25 GB Gemma 4 LLM, cloud API vault | Scope creep that drives multi-GB memory pressure (Snaply changelog `v0.1.67`/`v0.1.83`) and compromises V1 reliability and focus. |

---

## 3. Application Shell, Lifecycle & Windows

### 3.1 SwiftUI App + AppKit Delegate Architecture
- **Entry Point:** `@main struct HushApp: App` with `@NSApplicationDelegateAdaptor(AppDelegate.self)`.
- **Main Window:** Use **`Window("Hush", id: "main")`** (macOS 13+) rather than `WindowGroup`. `Window` enforces a strict single-instance primary window (disables `⌘N` window duplication), and `@Environment(\.openWindow)(id: "main")` cleanly focuses the existing window. Pair with **`Settings { SettingsView() }`** for standard `⌘,` binding.
- **Menu Bar (`NSStatusItem` vs `MenuBarExtra`):** Use **`NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)`** managed in `AppDelegate` rather than SwiftUI `MenuBarExtra`. `NSStatusItem` gives direct programmatic control over animated status icons (idle / listening / transcribing / warning), left-click vs right-click actions, and deterministic menu rebuilding without SwiftUI `MenuBarExtra` introspection hacks.

### 3.2 `⌘W` Close, `⌘Q` Quit & Dock Reopen Lifecycle
- **Keep Running on Close:** `AppDelegate.applicationShouldTerminateAfterLastWindowClosed(_:) -> false` ensures pressing `⌘W` or clicking the window close button closes only the main window while `NSStatusItem`, `HotkeyService` (`CGEventTap`), and system-wide dictation stay active.
- **Clean Quit (`⌘Q`):** When Hush is active, `⌘Q` (and the menu-bar "Quit Hush" item, `keyEquivalent: "q"`) invokes `NSApp.terminate(_:)`. `applicationWillTerminate(_:)` synchronously tears down the `CGEventTap`, stops any active `AVAudioEngine`, drops any in-memory PCM buffer, and flushes pending `HistoryStore` writes.
- **Activation Policy & Dock Reopen:**
  - **Default (`.regular`):** Keeps the Dock icon and top application menu visible. Implementing `applicationShouldHandleReopen(_:hasVisibleWindows:)` calls `NSApp.activate()` (macOS 14+ replacement for deprecated `activate(ignoringOtherApps:)`) and opens/orders front `"main"` if hidden.
  - **Optional *"Hide Dock Icon When Window Closed"* Toggle (Open Decision):** If enabled by the user, observing `NSWindow.willCloseNotification` **filtered specifically to the main and settings windows** (never HUD `NSPanel` close/hide) calls `NSApp.setActivationPolicy(.accessory)`, and opening the window calls `NSApp.setActivationPolicy(.regular)` + `NSApp.activate()`. *Trade-off:* In `.accessory` mode, Hush's top menu bar disappears so `⌘Q` targets the frontmost app unless the user uses the `NSStatusItem` menu; additionally, hiding the menu-bar icon in Control Center while in `.accessory` mode leaves no visual icon until relaunched or reopened.

### 3.3 Floating Non-Activating Recording HUD (`NSPanel`)
SwiftUI `Window` scenes cannot guarantee non-activating behavior across full-screen Spaces. Hush embeds SwiftUI HUD views inside an `NSHostingView` hosted by a custom `NSPanel` subclass (`FloatingHUDPanel`):
- `styleMask: [.nonactivatingPanel, .borderless]`
- `isFloatingPanel = true`, `becomesKeyOnlyIfNeeded = true`, `hidesOnDeactivate = false`
- `isOpaque = false`, `backgroundColor = .clear`, `hasShadow = false` (SwiftUI renders crisp visual styling/material)
- `level = .floating` (or `.statusBar` if overlapping menu-bar/full-screen overlays)
- `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]`
- Override `override var canBecomeKey: Bool { false }` and `override var canBecomeMain: Bool { false }`.
- **Placement & Lifecycle Guards:** Position near the bottom-center (or user-configured top/bottom offset) of the screen containing `NSEvent.mouseLocation` using `screen.visibleFrame`. Maintain a monotonic `hudGeneration: UInt64` counter so delayed auto-hide timers (`~4 s` notice hold or `~250 ms` fade-out) check `generation == currentGeneration` before calling `orderOut(nil)`.

---

## 4. Module Responsibilities & Component Contracts

### State Machine (`DictationCoordinator`)

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Arming : HotkeyDown (Mic and Model Ready)
    Idle --> Notice : HotkeyDown (Missing Mic or Model)
    Arming --> Listening : First Valid PCM Chunk
    Arming --> Idle : Esc, Cancel, or Hold under 0.3s
    Listening --> Processing : HotkeyUp (Duration 0.3s or more)
    Listening --> Idle : Esc, Cancel, or Short Tap under 0.3s
    Processing --> Notice : RMS Silent or VAD Zero Speech
    Processing --> Inserting : Transcript Ready (Non-Empty)
    Inserting --> Idle : Cmd+V Posted, Delayed Clipboard Restore
    Inserting --> Notice : Secure Field or AX Missing, Clipboard Fallback
    Notice --> Idle : Notice Timeout (~4s) or Next HotkeyDown
```

### Component Breakdown

| Component | Isolation / Threading | Core Responsibilities & Contract |
|---|---|---|
| **`PermissionsService`** | `@MainActor ObservableObject` / `@Observable` | Checks & prompts Microphone (`AVCaptureDevice.authorizationStatus(for: .audio)`), Accessibility (`AXIsProcessTrusted` / `AXIsProcessTrustedWithOptions`), and Input Monitoring (`CGPreflightListenEventAccess` / `CGRequestListenEventAccess`). Opens System Settings deep links; polls during Onboarding/Settings/System Check; never triggers premature OS prompts before user consent. |
| **`HotkeyService`** | Dedicated CFRunLoop / background thread + `@MainActor` events | Owns `CGEvent.tapCreate` (`.defaultTap` primary to swallow trigger keys; optional `.listenOnly` awareness). Supports modifier-only (`Right Command`, `Fn`, `Right Option`, etc. via `.flagsChanged`) and key combos (`Option+Space`, etc. via `.keyDown`/`.keyUp`) + `Esc` cancel while active. Filters `keyboardEventAutorepeat`, handles `.tapDisabledByTimeout`/`.tapDisabledByUserInput`, attaches `receivedAt: ContinuousClock.Instant`, and runs sleep/wake/session + `CGEventSource` stuck-key recovery. |
| **`AudioCaptureService`** | Actor / dedicated audio lock (`OSAllocatedUnfairLock`) | Creates and starts `AVAudioEngine` on demand; queries `inputNode.outputFormat(forBus: 0)` immediately before `installTap`; converts via `AVAudioConverter` (`Mastering` medium) to `16,000 Hz` mono non-interleaved `Float32` in RAM; computes RMS & peak via `Accelerate` (`vDSP`) for ~30 Hz HUD metering; emits readiness on first valid chunk; detects all-zero silent streams; handles `AVAudioEngineConfigurationChangeNotification` asynchronously; tears down engine & tap immediately on stop. |
| **`DictationCoordinator`** | `@MainActor` coordinator | Single source of truth driving the dictation state machine (`idle`, `arming`, `listening`, `processing`, `inserting`, `notice`). Enforces debounce/release grace, coordinates `AudioCaptureService`, `SpeechEngine`, `TextProcessingEngine`, `TextInsertionService`, `HistoryStore`, and `FloatingHUDController`, and discards PCM buffers immediately after inference or cancellation. |
| **`SpeechEngine`** *(protocol)* | `Sendable` async protocol | Abstracts ASR lifecycle from FluidAudio specifics: `var isLoaded: Bool`, `func loadModels(asrDirectory: URL, vadDirectory: URL) async throws`, `func transcribe(_ samples: [Float]) async throws -> TranscriptionOutput`, `func unload() async`. |
| **`FluidAudioSpeechEngine`** | `actor` conforming to `SpeechEngine` | Enforces `ModelHub.offlineMode = true`. Loads `VadManager(config:vadModel:)` (`Silero VAD v6.2.1`, MIT) and `AsrModels.loadLocal(...)` + `AsrManager`. Runs pre-ASR floor (`< 0.3 s` / `4,800` samples, `RMS < 0.002`), utterance-level Silero VAD gate (`~0.35–0.45` permissive threshold) + conservative `250–300 ms` edge trimming, and full-utterance `AsrManager.transcribe(_:decoderState:...)` (passing an initialized `TdtDecoderState`). |
| **`TextProcessingEngine`** *(protocol)* | `Sendable` protocol | `func process(_ rawText: String, options: TextProcessingOptions) -> String`. |
| **`DeterministicTextProcessor`** | `struct` conforming to `TextProcessingEngine` | `< 1 ms` offline cleanup: trims whitespace, collapses duplicate spaces, normalizes space before/after punctuation (`. , ? ! ; :`), strips `<unk>` / stray `▁` / control characters, and optionally strips conservative filler words (`um`, `uh`, etc.) when enabled. |
| **`TextInsertionService`** | `@MainActor` service | Checks `IsSecureEventInputEnabled()` and focused `AXUIElement` (`AXSecureTextField`). Resolves keyboard-layout `'v'` keycode (`TISCopyCurrentKeyboardLayoutInputSource` + `UCKeyTranslate`). Snapshots `NSPasteboard.general`, sets text + `org.nspasteboard.TransientType` & `AutoGeneratedType`, posts isolated `⌘V` via `CGEventSource(stateID: .privateState)`, restores clipboard after ~200 ms if `changeCount` unchanged, or falls back to persistent clipboard + HUD toast when Accessibility is unavailable. |
| **`HistoryStore`** | `actor` / `@MainActor` observable cache | Manages `~/Library/Application Support/Hush/history.json` via atomic writes (`Data.write(to:options:.atomic)`), strictly capped at `100` `Codable` entries (`id`, `createdAt`, `text`, `durationSeconds`, `modelId`). Zero audio files stored. |
| **`ModelManager`** | `actor` + `@MainActor` published progress | Manages manifest of pinned HF commits, file paths, byte sizes, and SHA-256 hashes. Runs disk preflight (`>= 2.5x`), resumable `URLSession` downloads into `Models/.staging/<id>-<uuid>/`, streaming `CryptoKit.SHA256` + `.mlmodelc` validation (`coremldata.bin`, `model.mil`), atomic directory promotion into `~/Library/Application Support/Hush/Models/<id>/<sha>/`, `isExcludedFromBackup = true`, and background `MLModel(contentsOf:)` compile warmup. |
| **UI Shell** | `@MainActor` SwiftUI + AppKit | `MainWindow` (`Window("Hush", id: "main")`: Onboarding/Welcome, System Check, Recent History, Model Status), `SettingsView` (`Settings` scene), `StatusBarController` (`NSStatusItem`), and `FloatingHUDController` (`FloatingHUDPanel`). |

---

## 5. ASR Runtime Evaluation: FluidAudio + Parakeet vs Alternatives

### 5.1 ASR Runtime Comparison

| Runtime | Hardware Path | Language / Integration | License | Why Selected or Rejected for Hush V1 |
|---|---|---|---|---|
| **FluidAudio + Parakeet CoreML** *(Selected)* | Apple Neural Engine (ANE) + CPU (`Preprocessor` `.cpuOnly`, `Encoder`/`Decoder`/`Joint` `.cpuAndNeuralEngine`) | Native Swift (`Package@swift-6.2.swift`, `traits: []`) | **Apache-2.0** (FluidAudio) + **MIT** (Silero VAD) + **CC-BY-4.0** (Parakeet) | 110–152x RTFx on Apple Silicon ANE, low power/GPU contention, native punctuation & capitalization, Apple-native CoreML deployment (`macOS 14+`), zero CMake/C++ Metal runtime quirks. |
| **`whisper.cpp` / `SwiftWhisper` / `WhisperKit`** | Metal GPU (`whisper.cpp` / `WhisperKit`) or CPU (`SwiftWhisper`) | C++ / Swift wrappers | MIT | `ggml-large-v3-turbo.bin` is **1,624.56 MB** (`q8_0`: 874 MB; `q5_0`: 574 MB); autoregressive decoding is ~10–18x RTFx vs Parakeet's 110–152x on ANE and suffers silence hallucination loops. `cmake` is absent on this machine; `SwiftWhisper` has had no commits since `2024-05-23` and omits Metal. |
| **`mlx-swift` / `mlx-audio-swift`** | Metal GPU only | Swift (`swift-tools-version: 6.3` in `mlx-audio-swift`) | MIT | Executes exclusively on Metal GPU (no ANE), increasing GPU memory-bandwidth contention, battery draw, and `metallib` shader build complexity. |
| **Apple `SFSpeechRecognizer`** | OS Speech daemon | System framework (`Speech`) | Apple SDK | Hard **1-minute audio duration limit**, locale-dependent offline availability, extra Speech Recognition TCC prompt, inconsistent punctuation across locales. |
| **Apple `SpeechAnalyzer` / `DictationTranscriber`** | OS Speech framework (`AssetInventory`) | System framework (`Speech`) | Apple SDK | Gated behind **`@available(anyAppleOS 26, *)`** (unavailable on `macOS 14` & `macOS 15`!), relies on OS-managed asset installation rather than app-pinned verified weights. |

### 5.2 Parakeet CoreML Model Comparison (for V1 Single-Model Choice)

All three candidates support `macOS 14.0+`, emit **native punctuation and capitalization**, and are licensed under **`CC-BY-4.0`**:

| Model (`AsrModelVersion`) | HuggingFace Repo | Download Size | Languages | Accuracy & Encoder Profile | V1 Assessment |
|---|---|---|---|---|---|
| **Parakeet Ultra** (`.ultra`) *(Recommended)* | `FluidInference/parakeet-ultra-coreml` | **632.16 MB** (`602.88 MiB`; `Encoder.mlmodelc` 595.21 MB `int8`) | 25 European langs (incl. English) | Test-clean **2.13%**, test-other **3.81%**, FLEURS mean **11.67%**; 8,192 vocab; ~110–151x RTFx | **Best overall quality.** `int8`-linear encoder avoids v3's 6-bit LUT token corruption (`#760`) while matching `v3 + Encoder_v2` size. |
| **Parakeet TDT v3** (`.v3`) *(Alt A)* | `FluidInference/parakeet-tdt-0.6b-v3-coreml` | **483.11 MB** (`460.73 MiB`; 6-bit LUT `Encoder` 446.15 MB; optional `Encoder_v2` = 632.17 MB total) | 25 European langs (incl. English) | Test-clean **2.27%**, test-other **4.12%**, FLEURS **14.81%**; >= 2 GB RAM; ~110–152x RTFx | **Smallest multilingual option** (~150 MB lighter download than Ultra); slightly lower FLEURS/English accuracy and subject to 6-bit LUT right-context edge cases unless using `Encoder_v2`. |
| **Parakeet TDT v2** (`.v2`) *(Alt B)* | `FluidInference/parakeet-tdt-0.6b-v2-coreml` | **464.41 MB** (`442.90 MiB`) | **English only** | Test-clean **~2.1%** WER; ~800 MB peak RAM; 1,024 blank id | **Smallest overall**, strong English accuracy, but zero multilingual support. |
| **Parakeet Redux** (`.redux`) *(Rejected)* | `FluidInference/parakeet-redux-coreml` | 220.46 MB (2-bit ternary) | 25 European langs | Test-clean 2.71%, test-other 5.12%; ~7 min first ANE compile | **Rejected:** requires **macOS 15+**, very slow initial ANE compile, slower runtime (~76–84x RTFx), worse WER. |
| **Underdog Bark 3.0 / Clean** (`.bark3`, `.bark3Clean`) *(Rejected)* | `FluidInference/bark-3.0-coreml` | ~436 / ~447 MB | English only | Requires macOS 15+ | **Rejected:** requires **macOS 15+**, and upstream `ConwayResearch` repos/`LICENSE` specify **`CC-BY-NC-4.0`** (non-commercial restriction), conflicting with FluidInference's `CC-BY-4.0` tag. |

---

## 6. Audio Capture, VAD Gating & Text Cleanup Pipeline

### 6.1 On-Demand `AVAudioEngine` Capture & Resampling
1. **Format Discovery:** Right before calling `inputNode.installTap(onBus: 0, bufferSize: ..., format: hardwareFormat, ...)`, read `let hardwareFormat = inputNode.outputFormat(forBus: 0)` and `guard hardwareFormat.sampleRate > 0 && hardwareFormat.channelCount > 0` (fail cleanly rather than crashing in Debug or silently continuing in Release).
2. **Conversion to `16 kHz` Mono `Float32`:** Use `AVAudioConverter(from: hardwareFormat, to: targetFormat)` configured with `AVSampleRateConverterAlgorithm_Mastering` and `.medium` quality (matching FluidAudio's `AudioConverter.ResamplerQuality.balanced`). Inside `converter.convert(to:error:withInputFrom:)`, maintain a per-call `didProvideInput` boolean so the closure supplies `.haveData` once and `.noDataNow` (`nil`) on subsequent pulls; allocate `outCapacity = AVAudioFrameCount(ceil(Double(inBuf.frameLength) * (16000.0 / hardwareFormat.sampleRate))) + 16`.
3. **In-Memory Ring / Array & Metering:** Append resampled `Float32` samples to a lock-protected (`OSAllocatedUnfairLock`) `[Float]` buffer. Compute chunk RMS (`vDSP.rootMeanSquare`) and peak (`vDSP.maximumMagnitude`) via `Accelerate` and throttle UI waveform updates to ~30 Hz.
4. **Device & Bluetooth Resilience:**
   - Observe `AVAudioEngineConfigurationChangeNotification`; dispatch **asynchronously** before stopping/rebuilding the engine (never deallocate inside the notification callback).
   - Monitor CoreAudio `kAudioHardwarePropertyDefaultInputDevice` (via `AudioObjectAddPropertyListener` on `kAudioObjectSystemObject`) for default mic swaps.
   - Recognize **AirPods / Bluetooth HFP/SCO**: starting `inputNode` negotiates SCO (~300–1000 ms latency and temporary 16 kHz / 8 kHz reconfiguration). Hold the HUD in *Arming* until non-empty buffers flow, and stop `AVAudioEngine` immediately on key-up so A2DP audio output quality restores right away.
   - Detect **silent-frame streams** (all samples `<= 1e-6` or zero) across active capture to surface mic-muted or revoked-TCC conditions cleanly.

### 6.2 Pre-ASR Guard & Utterance-Level Silero VAD Gate
- **Hard Floor & Silence Guard:**
  - Discard captures `< 0.3 s` (`< 4,800` samples at `16 kHz`, matching `ASRConstants.minimumAudioDurationSeconds`) as accidental taps before calling FluidAudio (which otherwise throws `ASRError.invalidAudioData`).
  - Discard captures whose global RMS `< 0.002` (`~ -54 dBFS`) immediately as digital silence.
- **Silero VAD v6.2.1 (`VadManager`, 1.06 MB, MIT):**
  - Processes 4096-sample (`256 ms`) chunks (+ 64-sample context, 128-d LSTM hidden/cell state) at `>1000x` RTFx on ANE.
  - **Threshold Tuning:** Configure a **permissive threshold (`0.35–0.45`)**, **not** FluidAudio's `VadConfig.default.defaultThreshold` (`0.85`), because FluidAudio's benchmarks report Silero recall dropping to `78.9%` on `musan-full` at `0.8` versus `100.0%` on `mini50` at `0.5`.
  - **Utterance Gate (Why NO Mid-Utterance Splitting):**
    1. If **zero** chunks cross threshold (e.g., typing noise or room fan on `>= 2.0 s` audio with `RMS >= 0.003`), abort cleanly with *"No speech detected"*. This avoids FluidAudio's `AsrManager+Pipeline` **5-pass empty-decode recovery penalty** (`emptyDecodeRecoveryPolicies`).
    2. Trim **only leading and trailing dead silence**, keeping **`250–300 ms` of pre-roll and post-roll padding** around the first and last speech chunks.
    3. **Do NOT split mid-utterance pauses into separate ASR calls:** Splitting breaks Parakeet's punctuation and capitalization context; FluidAudio's `AsrManager` already processes clips `> 15.0 s` (`240,000` samples) through `ChunkProcessor` (`~14.88 s` windows, `2.0 s` overlap, token deduplication, and seam-gap repair).

### 6.3 `TextProcessingEngine` & `DeterministicTextProcessor`
- **V1 Implementation (`DeterministicTextProcessor`):** Executes in `< 1 ms` with zero extra memory or downloads:
  1. Strip SentencePiece control/unknown artifacts (`<unk>`, stray `▁` markers, leading/trailing control characters).
  2. Trim outer whitespace and collapse repeated internal spaces/tabs while preserving intentional newlines.
  3. Normalize punctuation spacing (remove stray spaces before `. , ? ! ; :`, ensure single space after sentence punctuation before words).
  4. Optional conservative filler-word cleanup (e.g., standalone `um`, `uh`, `er` — **toggleable in Settings**, defaulting off unless approved).
- **Deferred Options (Post-V1):**
  - *Apple `FoundationModels` (`SystemLanguageModel` / `LanguageModelSession`):* Strictly `macOS 26.0+`, unavailable when Apple Intelligence is off/ineligible, enforces OS `Guardrails` (can refuse legitimate dictation containing profanity/sensitive topics), adds ~hundreds of ms latency, and creates prompt-injection exposure when dictating instructions.
  - *Local LLMs (`mlx-swift` / Gemma 4):* Deferred due to 1–5 GB disk/RAM footprint and Metal contention.
  - *`NemoTextProcessing` (`TextNormalizer` FST ITN):* Disabled in V1 via `traits: []` (saves ~8 MB binary slice per architecture and avoids ITN edge cases like `"no one"` -> `"no 1"` unless `smallNumbersAsWords: true` is carefully tuned post-V1).

---

## 7. Global Shortcuts, Text Insertion & Permissions Architecture

### 7.1 `HotkeyService` (`CGEventTap`)
- **Why `CGEvent.tapCreate`:** Carbon `RegisterEventHotKey` cannot bind modifier-only keys (`Right Command`, `Fn`/Globe, `Right Option`), and `NSEvent.addGlobalMonitorForEvents` is passive-only and cannot swallow trigger shortcuts. `CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, ...)` supports both modifier-only (`.flagsChanged`) and multi-key combos (`.keyDown`, `.keyUp`) and returns `nil` to swallow triggers. (Keep `.listenOnly` / fallback awareness if only Input Monitoring is granted or during onboarding).
- **Keycodes & Flags (`HIToolbox/Events.h`):**
  - Default `Right Command` (`kVK_RightCommand` = `0x36`, `.maskCommand`), `Fn`/Globe (`kVK_Function` = `0x3F`, **`.maskSecondaryFn`**—not `.maskFunction`), `Right Option` (`kVK_RightOption` = `0x3D`), `Left Option` (`0x3A`), `Left/Right Control` (`0x3B`/`0x3E`), plus combos like `Option + Space`.
- **Autorepeat, `Esc` Cancel & Stuck-Key Recovery:**
  - Ignore `.keyDown` events where `event.getIntegerValueField(.keyboardEventAutorepeat) != 0`; track edge state (`isPressed`) for `.flagsChanged`.
  - Register `Esc` (`kVK_Escape` = `0x35`) interception only while recording/arming is active to cancel cleanly.
  - Keep the C callback strictly non-blocking (`O(1)`); handle `.tapDisabledByTimeout` and `.tapDisabledByUserInput` by immediately calling `CGEvent.tapEnable(tap: tap, enable: true)`.
  - Listen to `NSWorkspace.willSleepNotification`, `didWakeNotification`, and `sessionDidResignActiveNotification`, plus run a lightweight periodic check against `CGEventSource.flagsState(.combinedSessionState)` / `CGEventSource.keyState(.combinedSessionState, key:)` while recording is active so modifier releases missed during sleep/focus transitions never leave the mic stuck open.
- **OS Caveats:**
  - **`Fn`/Globe:** macOS Keyboard settings (*"Press 🌐 key to..."*) intercept Globe unless swallowed by `.defaultTap` or configured to *Do Nothing* in System Settings.
  - **Secure Input:** While `IsSecureEventInputEnabled()` is active (password fields, 1Password, `sudo`), `CGEventTap` stops delivering `keyDown`/`keyUp` events (though `FlagsChanged` modifier-only bindings continue arriving).

### 7.2 `TextInsertionService`
- **Primary Strategy (Layout-Aware Synthetic `⌘V` + Safe Clipboard Restore):**
  - *Why not `AXUIElement` direct insertion?* Fails (`kAXErrorAttributeUnsupported`) in terminals (`Terminal.app`, `iTerm2`, `Ghostty`, `Warp`) and breaks/ignores edits in Electron/VS Code/Monaco/Chromium/Firefox.
  - *Why not `CGEventKeyboardSetUnicodeString`?* Truncates multi-line text across apps and turns `\n` into Return (accidentally submitting chats/forms).
  - *Synthetic `⌘V` steps:*
    1. **Secure Guard:** Abort auto-paste if `IsSecureEventInputEnabled()` is true or focused `AXUIElement` has `kAXRoleAttribute == kAXTextFieldRole` and `kAXSubroleAttribute == kAXSecureTextFieldSubrole` (`AXSecureTextField`); show a safe non-blocking notice.
    2. **Accessibility Check:** Verify `AXIsProcessTrusted()` (and `CGPreflightPostEventAccess()`). If denied, write transcript to `NSPasteboard.general` **without** `TransientType` and **without** scheduling restore, and show HUD toast: **`"Copied to clipboard — press ⌘V to paste"`**.
    3. **Snapshot:** Eagerly read `NSPasteboard.general.pasteboardItems` and extract `(NSPasteboard.PasteboardType, Data)` via `item.data(forType:)`, building fresh `NSPasteboardItem` objects for later restoration.
    4. **Write with Markers:** `pb.clearContents()`, write `.string` transcript plus empty `Data()` for `org.nspasteboard.TransientType` and `org.nspasteboard.AutoGeneratedType` (suppressing clipboard manager capture). Record `expectedChangeCount = pb.changeCount`.
    5. **Isolated Keystroke Injection:** Resolve `'v'` keycode for current layout via `TISCopyCurrentKeyboardLayoutInputSource` + `UCKeyTranslate` (fallback `kVK_ANSI_V = 0x09`). Create **`CGEventSource(stateID: .privateState)`** (so physically releasing `Right Command` or `Option` never mutates `⌘V` into `⌥⌘V` Paste and Match Style), and post `keyDown` & `keyUp` with `flags = .maskCommand`.
    6. **Guarded Async Restore:** Wait **`~200 ms`** (allowing Chromium/Electron apps to read `NSPasteboard` asynchronously), then restore prior `NSPasteboardItem` snapshot **only if** `pb.changeCount == expectedChangeCount`.

### 7.3 `PermissionsService` APIs
- **Microphone:** `AVCaptureDevice.authorizationStatus(for: .audio)` / `await AVCaptureDevice.requestAccess(for: .audio)` (or `AVAudioApplication.shared.recordPermission` on macOS 14+). Deep link: `x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone`.
- **Accessibility:** `AXIsProcessTrusted()` and `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)`. Deep link: `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`. *(Note: On `macOS 27.3+` SDKs, `AXUIElement.h` adds `kAXTrustedCheckOptionTargetBundleIdentifier: kAXTrustedCheckTargetAllApplications` (`@available(macOS 27.3, *)`), which should be passed to `AXIsProcessTrustedWithOptions` so per-app partial grants don't falsely report global trust.)*
- **Input Monitoring (only if fallback/listen-only mode is needed):** `CGPreflightListenEventAccess()` / `CGRequestListenEventAccess()`. Deep link: `x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent`.

---

## 8. Model Management, Packaging, Hardened Runtime & Persistence

### 8.1 App-Isolated Model Management (`ModelManager`)
FluidAudio's built-in `FileDownloader` shares `~/Library/Application Support/FluidAudio/Models/` across all apps, defaults `.ultra`/`.v3`/`.v2` revisions to mutable `"main"`, skips SHA-256 verification on primary downloads, and omits Time Machine exclusion. Hush implements a dedicated `ModelManager`:
1. **Isolated Storage + Backup Exclusion:** Store models under `~/Library/Application Support/Hush/Models/<model-id>/<pinned-sha>/` and apply `URLResourceValues.isExcludedFromBackup = true` on `Hush/Models/`.
2. **Offline Guard:** Set `ModelHub.offlineMode = true` before initializing any FluidAudio types and load strictly via `AsrModels.loadLocal(from:version:)` and `VadManager(config:vadModel:)` (`MLModel(contentsOf:)`).
3. **Pinned Manifest & Preflight:** Bundle a signed/versioned manifest containing exact HuggingFace commit SHAs, relative paths, byte lengths, and expected SHA-256 digests (`lfs.oid` / file hash) for the selected Parakeet model and Silero VAD v6.2.1. Before downloading, verify `URLResourceValues.volumeAvailableCapacityForImportantUsageKey >= 2.5 * totalDownloadBytes`.
4. **Resumable Staging & Validation:** Stream into same-volume `Models/.staging/<model>-<uuid>/` using `.partial` + `.etag` (`Range` / `If-Range`, `206` `Content-Range` checks, stall watchdog, non-HTML validation). Verify byte size, streaming `CryptoKit.SHA256`, and `.mlmodelc` structure (`coremldata.bin`, `model.mil` closing `}` and non-empty `@model_path/` targets, no `.partial` files) before atomic `replaceItemAt` / `moveItem` promotion and writing a `.verified` marker, followed by background `MLModel(contentsOf:)` compile warmup.

### 8.2 Packaging, Entitlements & Distribution
- **No App Sandbox (`com.apple.security.app-sandbox` ABSENT):** App Sandbox blocks `.defaultTap` global shortcut interception, cross-app `CGEvent.post` keystrokes, and `AXUIElement` inspection, and Mac App Store guidelines forbid cross-app paste injection.
- **Non-Sandboxed Hardened Runtime:** Enable `ENABLE_HARDENED_RUNTIME = YES` (`codesign --options runtime --timestamp`), signed with **Developer ID Application** and notarized via `notarytool` for direct `.dmg` distribution.
- **Required Entitlements & `Info.plist` Keys:**
  - Entitlements plist: **only** `com.apple.security.device.audio-input = true` (Hardened Runtime microphone entitlement; **do not** use sandbox-only `com.apple.security.device.microphone`, and **do not** add non-existent keys such as `com.apple.security.accessibility`).
  - `Info.plist`: `NSMicrophoneUsageDescription` (Note: `NSAccessibilityUsageDescription` does not exist in Apple's official `DVTCorePlistStructDefs.xcplugindata` schema).

### 8.3 Local Persistence (`HistoryStore` & `SettingsStore`)
- **Dictation History (`~/Library/Application Support/Hush/history.json`):** `Codable` array serialized atomically (`Data.write(to: url, options: .atomic)`), capped at **`100` entries** (newest first; oldest pruned on insert). Sub-millisecond I/O (`< 100 KB`), zero schema migration risk, zero permanent audio retention.
- **Settings:** Stored in `UserDefaults.standard` / `@AppStorage` wrapped in a typed `SettingsStore` observable across both SwiftUI views and AppKit background services.

---

## 9. License & Dependency Audit

| Layer / Component | Source / Identifier | License | Distribution & Architectural Impact |
|---|---|---|---|
| **Hush Application Code** | First-party Swift / SwiftUI / AppKit source | User choice (e.g., Proprietary or MIT — TBD) | Clean separation via `SpeechEngine` / `TextProcessingEngine` protocols; zero copyleft contagion. |
| **Apple System Frameworks** | `SwiftUI`, `AppKit`, `AVFoundation`, `Accelerate`, `CoreML`, `CoreGraphics`, `Carbon.HIToolbox`, `ApplicationServices`, `CryptoKit` | Apple SDK License | Standard macOS system libraries; no external attribution beyond standard macOS notices. |
| **FluidAudio (Core Swift Library)** | `FluidInference/FluidAudio` (`e2097ea` / `0.18.7`) via Swift `6.2+` manifest `traits: []` | **Apache-2.0** | Permissive commercial & closed/open-source compatible; preserve Apache-2.0 copyright/NOTICE in About/Credits. |
| **FluidAudio C/C++ Subtargets (`FastClusterWrapper`, `MachTaskSelfWrapper`)** | Declared unconditionally in `Package@swift-6.2.swift` | **BSD-2-Clause** (`fastcluster`) / **Apache-2.0** (`MachTaskSelfWrapper`) | Permissive; preserve BSD-2-Clause notice (`© 2011 Daniel Müllner`, `© Google Inc.`) in Licenses view. |
| **FluidAudio `TTS` Trait (`LuxTtsG2pResources`)** | `Package@swift-6.2.swift` target `LuxTtsG2pResources` *(Gated on `TTS` trait)* | **GPL-3.0-or-later** (`eSpeak NG` lexicon/aux) + **CC-BY-SA-4.0** (`FrequencyWords`) + Unlicense | **EXCLUDED via `traits: []`.** `Package.swift` (`< 6.2`) links this unconditionally; Hush MUST integrate FluidAudio via a **Swift 6.2+ manifest (`Package@swift-6.2.swift`) with `traits: []`** (via a local Swift 6.2 shim package if `.xcodeproj` lacks trait UI) so GPL/CC-BY-SA G2P files never enter the app bundle. |
| **FluidAudio `NemoTextProcessing` Trait** | `text-processing-rs` `v0.3.4` (`NemoTextProcessing.xcframework.zip`, ~49 MB download / ~8 MB per slice) | **Apache-2.0** + **MIT OR Apache-2.0** | **EXCLUDED via `traits: []`** in V1 (saves binary size & Rust runtime overhead; `TextNormalizer.isNativeAvailable` cleanly evaluates `false`). Permissive if ever opted into post-V1. |
| **FluidAudio `Diarizer` Trait** | `Diarizer` Swift compilation condition (`Package@swift-6.2.swift`) | Apache-2.0 (`vbx` etc.) | **EXCLUDED via `traits: []`** in V1 (unused diarization code compiled out). |
| **Silero VAD v6.2.1** | `FluidInference/silero-vad-coreml` (`1.06 MB`) | **MIT** | Permissive; include MIT attribution in Licenses view. |
| **Parakeet Ultra / TDT v3 / TDT v2 Weights** | `FluidInference/parakeet-ultra-coreml` / `v3-coreml` / `v2-coreml` (upstream NVIDIA / Moondream) | **CC-BY-4.0** | Commercially permissive with attribution; include NVIDIA / Moondream / FluidInference `CC-BY-4.0` attribution in Hush About/Acknowledgments. |
| **Underdog Bark 3.0 / Clean** *(Rejected)* | `FluidInference/bark-3.0-coreml` <- `ConwayResearch/Underdog-Bark-3.0[-Clean]` | **⚠️ CC-BY-NC-4.0** (upstream `ConwayResearch` `LICENSE`) vs `CC-BY-4.0` tag | **REJECTED.** Upstream non-commercial license conflicts with commercial/general distribution and requires `macOS 15+`. |

---

## 10. Major Risks & Mitigations

| Risk | Severity | Impact | Concrete Mitigation |
|---|---|---|---|
| **Ad-Hoc Debug Signing Resets TCC Permissions** | High | Every Xcode rebuild changes CDHash, silently causing `AXIsProcessTrusted()` and `CGPreflightListenEventAccess()` to return `false` while System Settings toggles still appear ON. | Mandate signing Debug builds with a persistent **`Apple Development`** certificate (binding TCC Designated Requirement to Team ID + Bundle ID) and document `tccutil reset` in `DEVELOPMENT.md`. |
| **FluidAudio Swift < 6.2 Links GPL/CC-BY-SA `LuxTtsG2pResources`** | Critical | Building with Swift `< 6.2` or default traits bundles GPL-3.0-or-later / CC-BY-SA-4.0 G2P files into Hush. | Integrate FluidAudio strictly through a **`// swift-tools-version: 6.2`** local shim package declaring `traits: []`, verified in CI/build audit (`LuxTtsG2pResources` absent from built `.app/Contents/Resources`). |
| **FluidAudio Default Downloader Uses `"main"`, Skips SHA-256 & Shares Global Cache** | High | Corrupt/incomplete downloads, silent upstream weight changes, Time Machine bloat, and collisions with existing `2.9 GB` global `FluidAudio/Models` cache. | Enforce `ModelHub.offlineMode = true`, implement `ModelManager` with pinned SHAs, streaming `CryptoKit.SHA256`, `.mlmodelc` structural validation, `Hush/Models/` isolation, and `isExcludedFromBackup = true`. |
| **AirPods / Bluetooth HFP/SCO Negotiation Delay** | High | First `300–1000 ms` of speech can be dropped or distorted when `AVAudioEngine` switches AirPods from A2DP to SCO. | Keep HUD in *Arming* until first non-empty hardware buffer arrives, avoid false short-tap errors during SCO setup, and tear down `AVAudioEngine` immediately on key release. |
| **Modifier Bleed & Async Paste Timing on Synthetic `⌘V`** | High | Physically held `Option`/`Control` during key release mutates `⌘V` into `⌥⌘V` (Paste and Match Style); early clipboard restore breaks Chromium/Electron paste. | Post `⌘V` via **`CGEventSource(stateID: .privateState)`**, resolve keycode via `TISCopyCurrentKeyboardLayoutInputSource` + `UCKeyTranslate`, and wait **`~200 ms`** guarded by `pb.changeCount` before restoring. |
| **Silero VAD Default `0.85` Drops Soft Speech** | Medium | FluidAudio benchmarks show Silero recall falls to `78.9%` on `musan-full` at `0.8`. | Override `VadConfig` threshold to **`0.35–0.45`** purely as an utterance gate + `250–300 ms` edge trimmer, never splitting mid-utterance pauses. |
| **Secure Input / `Fn` Key Interception** | Medium | Password fields (`IsSecureEventInputEnabled()`) block `CGEventTap` `keyDown`/`keyUp`; macOS Globe settings hijack `Fn`. | Default shortcut to **`Right Command`** (`.flagsChanged` remains active even during Secure Input); guard `TextInsertionService` against `AXSecureTextField` / `IsSecureEventInputEnabled()`. |
| **`.accessory` Activation Policy Side Effects** | Low–Med | Hiding Dock icon removes `⌘Q` menu bar and creates an unreachable background app if Control Center hides the status item. | Default to **`.regular`** activation policy (`⌘W` closes window, Dock click reopens) and treat `.accessory` window-close Dock hiding strictly as an opt-in preference. |

---

## 11. Approved Decisions (Signed Off)

| # | Decision | Approved Choice | Architectural Impact |
|---|---|---|---|
| **1** | **Single V1 Speech Model** | **Parakeet Ultra** (`parakeet-ultra-coreml`, **632.16 MB**, 25 EU langs, `CC-BY-4.0`) | Pinned HuggingFace manifest, `~1.6 GB` 2.5x download preflight, ANE execution. |
| **2** | **Minimum macOS Target** | **`macOS 14.0` (Sonoma)** | `MACOSX_DEPLOYMENT_TARGET: 14.0` in `project.yml`. |
| **3** | **Default Shortcut Trigger Mode** | **Press to toggle** (configurable to **Hold to talk**) | `AppState.shortcutActivationMode` & `HotkeyService.triggerMode`. |
| **4** | **Default Global Hotkey** | **`⌥ Space`** (with `Right Command`, `Fn`, `Right Option`, and custom presets) | Default shortcut binding in `HotkeyService`. |
| **5** | **Dock Visibility Preference** | **`.regular`** (Dock icon visible) | Predictable `⌘Q` and Dock-reopen behavior. |
| **6** | **Filler-Word Cleanup Default** | **ON by default** (toggleable in Settings) | `DeterministicTextProcessor` enables conservative filler removal by default. |
| **7** | **Hush App Source License** | **MIT License** | Compatible with FluidAudio (`traits: []`, Apache-2.0), Silero VAD (`MIT`), and Parakeet (`CC-BY-4.0` with attribution). |

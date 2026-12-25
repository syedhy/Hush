# Hush — Product Requirements Document (PRD)

**Status:** Shipped v0.1.0 (note: original Phase 0 spec below updated for key code divergences — see inline notes)  
**Target Platform:** macOS on Apple Silicon (`arm64`), minimum deployment target **`macOS 14.0` (Sonoma)** *(Compact Multilingual & Phonon 2.5 require macOS 15+; Apple Intelligence cleanup requires macOS 26+)*  
**Distribution:** Direct distribution (notarized, non-sandboxed Hardened Runtime `.dmg` / `.app`)  
**Source License:** MIT License

---

## 1. Product Vision & Overview

**Hush** is a fast, native macOS local AI dictation application for Apple Silicon Macs. It lets users press a global push-to-talk shortcut in any application—browsers, terminals, editors, email, chat—speak naturally, and have accurately punctuated text inserted directly at their cursor within milliseconds, with zero cloud dependency.

### Core Product Pillars
1. **100% Local & Private:** All voice activity detection, speech recognition, and text cleanup run entirely on-device using Apple Neural Engine (ANE) / CPU. Audio and transcripts never leave the Mac, no account or sign-in is required, and optional `.wav` recording clips are kept strictly locally (default: **2 weeks**, Favorites protected; opt-out via `"Don't save audio"` in Settings).
2. **Native Mac Ergonomics:** Built in native Swift, SwiftUI, and AppKit—lightweight memory footprint, instant cold/warm response, crisp floating non-activating HUD, true menu-bar + window lifecycle (`⌘W` keeps dictation alive; `⌘Q` exits cleanly).
3. **Reliable Everywhere:** Works seamlessly across Cocoa apps, Electron/Chromium (VS Code, Slack, Discord), web browsers, and terminals via layout-aware paste insertion and safe clipboard preservation, with clean fallback when Accessibility permission is unavailable.
4. **Focused V1 Scope:** Does one job exceptionally well—push-to-talk dictation—without bloating the app with meeting-note recorders, multi-gigabyte local LLMs, cloud API managers, or voice-chat assistants.

---

## 2. Target Audience & System Requirements

### Primary Users
- Mac developers, writers, and knowledge workers on Apple Silicon who want fast, private, zero-latency dictation across terminals, IDEs, browsers, and messaging apps without cloud subscriptions or audio leaving their machine.

### Hardware & OS Requirements
- **Processor:** Apple Silicon (`arm64`: M1 / M2 / M3 / M4 and newer). Intel (`x86_64`) Macs are **not supported** because the CoreML/ANE speech stack requires Apple Silicon.
- **Operating System:** Recommended minimum **`macOS 14.0` (Sonoma)** *(open decision: `macOS 14.0` vs `macOS 15.0` Sequoia)*.
- **Memory & Disk:** Recommended `8 GiB+` unified memory (baselined on `16 GiB` M3) and `~2 GiB` free disk space during initial model download/CoreML compilation (`~633 MB` active model footprint on disk + compiled CoreML cache).

---

## 3. Core User Experience & Functional Requirements

### 3.1 First-Launch Onboarding & Guided Setup
On first launch, Hush opens a single main window and walks the user sequentially through setup (persisting progress across relaunches if permissions require a restart):
1. **Welcome & Privacy Promise:** Clear explanation of offline, on-device processing and zero audio retention.
2. **Permissions Setup (Sequential, Non-Spammy):**
   - **Microphone Access** (required to capture voice during dictation).
   - **Accessibility Access** (required for global push-to-talk key suppression and automatic paste insertion into other apps; explains clearly that without Accessibility, Hush still works via copy-to-clipboard fallback or non-swallowing monitoring where permitted).
   - **Input Monitoring Guidance** (prompted/checked only if needed for non-Accessibility fallback monitoring; event tap initialization is deferred until permissions are confirmed so macOS never fires unexpected prompts at cold launch).
   - Direct "Open System Settings" deep links and live status polling while Onboarding or Settings is open, plus an explicit **"Relaunch Hush"** action if macOS requires restart after granting Accessibility.
   - If a returning user later revokes Microphone permission, Hush surfaces an actionable non-blocking recovery prompt before recording.
3. **Speech Model Download & Warmup:**
   - Displays exact download size, disk-space preflight check, resumable progress bar, checksum verification status, and CoreML compilation warmup status so the user's first dictation is fast.
   - Zero silent background downloads: model downloads begin only with user consent during onboarding or from Model Settings.
4. **Shortcut Setup & Quick Practice:**
   - Defaults to **`⌥ Space`** in **Press to toggle** mode (with **Hold to talk**, presets such as `Right Command`, `Fn` / Globe, `Right Option`, and custom shortcut recording).
   - Includes a brief live practice area ("Press your shortcut and say a sentence") so the user verifies mic level, transcription, and insertion before closing onboarding.

### 3.2 Push-to-Talk Dictation Loop (Primary Workflow)
1. **Trigger Press (Key-Down):**
   - User presses and holds the configured global shortcut (default: `Right Command`) from any app or Space.
   - Hush swallows the shortcut event (when `.defaultTap` / Accessibility is active) so the active app receives no stray shortcut input.
   - `AVAudioEngine` initializes on demand (microphone privacy indicator turns on **only** while dictating).
   - Non-activating floating HUD appears near the active cursor/monitor without stealing window focus from the target app.
   - **Arming -> Listening Readiness:** If an external/Bluetooth input (e.g., AirPods HFP/SCO) requires link negotiation, the HUD shows an *Arming...* state until the first valid audio frames arrive, then transitions to *Listening* with a smooth live audio waveform (~30 Hz) and optional subtle start chime.
2. **Cancellation & Short-Tap Safety:**
   - Pressing **`Esc`** during recording or arming immediately cancels the session, discards the in-memory audio buffer, closes the audio engine, and hides the HUD without touching the clipboard.
   - Recordings shorter than **`0.3 seconds`** (4,800 samples at 16 kHz) or pure silence are immediately discarded as accidental key taps without invoking speech inference.
3. **Trigger Release (Key-Up):**
   - `AVAudioEngine` stops immediately and removes its input tap (turning off the macOS orange mic dot and releasing any Bluetooth SCO link).
   - HUD smoothly transitions to *Transcribing...*.
   - **Pre-ASR VAD Gate:** Silero VAD checks the in-memory PCM buffer at a permissive threshold (`~0.35–0.45`). If zero speech frames are detected (e.g., pure keyboard clatter or fan noise), Hush aborts cleanly with a brief *"No speech detected"* notice in the HUD—avoiding hallucinated output or wasted CPU/ANE passes.
   - **Edge Trimming & Recognition:** Excessive leading/trailing silence is trimmed with generous `250–300 ms` pre/post padding (without splitting mid-utterance pauses), and the speech engine transcribes the full utterance on ANE with native punctuation and capitalization.
   - **Deterministic Text Cleanup:** Sub-millisecond cleanup fixes whitespace/punctuation spacing, strips any model control/unknown artifacts (`<unk>`), and applies optional filler-word cleanup if enabled.
4. **Text Insertion & Clipboard Safety:**
   - **Secure Input / Password Guard:** If macOS Secure Event Input is active or the focused element is a password/secure field (`AXSecureTextField`), Hush refuses to auto-paste into the sensitive field and notifies the user cleanly.
   - **Standard Insertion:** When Accessibility is granted, Hush snapshots the user's current `NSPasteboard.general` contents, writes the transcript tagged with transient/auto-generated pasteboard markers (so clipboard history managers ignore it), triggers a keyboard-layout-aware synthetic `⌘V` isolated from any lingering physical modifier keys, and restores the user's previous clipboard contents after a short async grace window (~200 ms) guarded by `changeCount`.
   - **Accessibility Fallback:** If Accessibility/PostEvent permission is denied or unavailable, Hush places the transcript cleanly on `NSPasteboard.general` (without restoring over it) and displays a non-blocking HUD toast: **`"Copied to clipboard — press ⌘V to paste"`**.
   - **In-Memory Audio Disposal:** Immediately after transcription finishes (or cancels/fails), the raw PCM buffer is discarded from memory.

### 3.3 Application Shell, Window & Menu Bar Presence
- **Main Window (`Window("Hush", id: "main")`):**
  - Single-instance management window (no `⌘N` window multiplication).
  - Contains:
    - **Overview / Status & Quick Test:** Active model status, shortcut badge, quick **System Check** diagnostic banner (Microphone, Accessibility, Model readiness, Disk space).
    - **Recent Dictations (History):** Up to the most recent **50** transcripts (plus starred Favorites) with timestamp, word/duration metadata, one-click Copy, optional local `.wav` playback (default retention: 2 weeks, opt-out available), and Delete / Clear All.
    - **Settings (`⌘,` or embedded tab):** General (launch at login, dictation sound cues, HUD toggle, optional Dock behavior), Shortcut configuration, Audio Input selection, Model management (verify/redownload/delete), and Text Cleanup preferences.
- **Menu Bar (`NSStatusItem`):**
  - Persistent menu-bar icon reflecting idle / listening / processing / warning states.
  - Menu actions: Open Hush Window, Copy Last Transcript, Active Model & Microphone summary, Run System Check, Settings (`⌘,`), Quit Hush (`⌘Q`).
- **Lifecycle (`⌘W` vs `⌘Q` & Dock Behavior):**
  - Pressing **`⌘W`** or clicking the red close button closes the main window while Hush keeps running in the menu bar and system-wide dictation remains active (`applicationShouldTerminateAfterLastWindowClosed -> false`).
  - Clicking the **Dock icon** when the window is closed brings the main window back to focus (`applicationShouldHandleReopen`).
  - Pressing **`⌘Q`** (when Hush is active) or clicking **Quit Hush** in the menu bar performs a full, clean shutdown: tears down the event tap, stops any active audio capture, flushes pending atomic history writes, and exits.

### 3.4 History & Data Management
- **Local History Cap:** Retains at most the **50 most recent** non-favorite dictations in `~/Library/Application Support/Hush/history.json`. Older non-favorite entries are pruned automatically on insert.
- **Optional Local Audio Retention:** By default, `RecordingRetentionPeriod` is **2 weeks** (`.weeks2`), storing 16 kHz mono `.wav` clips in `~/Library/Application Support/Hush/recordings/` for inline replay and re-transcription (Favorites are protected until unfavorited or deleted). Users can switch retention to **Don't save audio**, **Keep with history**, **3 days**, or **3 months** in Settings.

---

## 4. V1 Scope & Explicit Non-Goals

| Capability | V1 Scope | Explicit Non-Goal / Deferred (Post-V1) |
|---|---|---|
| **Architecture & Hardware** | Native Swift/SwiftUI/AppKit, Apple Silicon (`arm64`) only | Intel (`x86_64`), iOS/iPadOS |
| **Distribution** | Direct notarized `.dmg` / `.app` (non-sandboxed Hardened Runtime) | Mac App Store / App Sandbox builds |
| **Speech Recognition** | 6 selectable offline CoreML models (Parakeet Ultra/v2/v3/Redux/110M + Phonon 2.5 ANE) + Silero VAD v6.2.1 gate | Whisper/MLX cloud engines |
| **Trigger Model** | Global **`⌥ Space`** (**Press to toggle** default, optional **Hold to talk**, `CGEventTap`, `Esc` cancel) | Voice-activated wake words, continuous always-on mic listening |
| **Audio Handling** | On-demand `AVAudioEngine` -> 16 kHz mono Float32; optional local `.wav` retention (default **2 weeks**, opt-out); drag-and-drop audio file import | System audio capture, cloud upload |
| **Text Cleanup** | Deterministic `<1 ms` cleanup (+ optional filler toggle) + optional on-device Apple `FoundationModels` (`macOS 26+`) | External cloud LLM APIs |
| **Text Transformation** | Plain dictated text insertion + `"scratch that"` single-word delete | Coding modes, prompt-based rewriting of selected text, translation |
| **Customization** | Shortcut & activation mode, input device, cleanup toggles, custom dictionary & snippets | Team SSO/admin |
| **Product Surface** | Global dictation + 100-entry text history + Settings + System Check | Meeting Notes, speaker diarization, call detection, team SSO/admin |
| **Updates & Licensing** | Manual check / clean direct install | Sparkle auto-updater, paid licensing/telemetry servers |

---

## 5. Privacy, Security & Offline Guarantees

1. **Offline-by-Construction Runtime:** Once the user downloads the local speech model, Hush sets the speech framework to strict offline mode (`ModelHub.offlineMode = true`) and loads only pre-verified local CoreML bundles. Dictation never touches the network.
2. **Zero Account & Zero Telemetry:** No login, no analytics SDKs, no crash uploaders, and no usage tracking.
3. **Optional Local Audio Retention:** When `RecordingRetentionPeriod` is `.never`, audio samples exist only in memory and are discarded immediately. Under the current default (`.weeks2`), local 16 kHz mono `.wav` clips are saved strictly on-device in `~/Library/Application Support/Hush/recordings/` and auto-pruned after 2 weeks (Favorites protected).
4. **Time Machine Hygiene:** Model weights under `~/Library/Application Support/Hush/Models/` are flagged with `isExcludedFromBackup = true` so multi-hundred-megabyte downloads do not bloat user Time Machine backups.
5. **Clipboard Privacy:** Transient paste operations attach `org.nspasteboard.TransientType` and `org.nspasteboard.AutoGeneratedType` so third-party clipboard history utilities do not record dictated snippets when restoring the user's clipboard, and secure password inputs (`AXSecureTextField` / `IsSecureEventInputEnabled`) are respected.

---

## 6. Acceptance Criteria (V1 Release Gate)

1. **Dictation Accuracy & Speed:**
   - Warmed single-utterance dictation (`<= 15 s` spoken phrase) completes VAD + Parakeet inference + deterministic cleanup in `< 500 ms` after key release on Apple M3 (`16 GiB`).
   - Clips `> 15 s` transcribe cleanly end-to-end without clipping or dropped middle clauses.
   - Accidental taps (`< 0.3 s`) and pure room-noise holds emit zero hallucinated words.
2. **System-Wide Compatibility & Focus Integrity:**
   - Showing, updating, and hiding the floating HUD **never** steals keyboard focus from the active target app across Spaces or full-screen apps.
   - Synthetic `⌘V` inserts cleanly across native Cocoa apps (TextEdit/Notes), Chromium/Electron apps (VS Code, Chrome, Slack), and terminals (Terminal.app, Ghostty/iTerm2), including on non-QWERTY layouts (e.g., Dvorak), and restores the user's prior text/image clipboard afterward.
   - Revoking Accessibility triggers clean clipboard-only fallback with the *"Copied to clipboard — press ⌘V to paste"* HUD notice.
3. **Lifecycle & Hardware Resilience:**
   - `⌘W` hides the main window while leaving global shortcuts and menu bar functional; Dock icon click reopens the window; `⌘Q` terminates cleanly with zero dangling audio taps or event taps.
   - Mic privacy indicator disappears immediately upon shortcut release.
   - Unplugging/switching default audio input devices mid-idle or after sleep recovers automatically on the next dictation without crashing.
4. **Model Integrity & Storage:**
   - All downloaded model files pass byte-size, SHA-256 checksum, and `.mlmodelc` structural validation in staging before becoming active; interrupted downloads resume cleanly; `Hush/Models` is isolated from `~/Library/Application Support/FluidAudio/Models` and excluded from Time Machine.
5. **History Persistence:**
   - History persists atomically across quits and force-terminations, capped at `50` recent non-favorite entries (Favorites preserved), with `.wav` clips retained only per user's `RecordingRetentionPeriod` setting (default: 2 weeks).

---

## 7. Approved Product Decisions (Signed Off)

The following product choices have been approved by the user:

1. **V1 Single Default Speech Model:** **Parakeet Ultra** (`parakeet-ultra-coreml`, **632.16 MB**, 25 European languages including English, `CC-BY-4.0`, fastest/highest accuracy on Apple Neural Engine).
2. **Minimum macOS Deployment Target:** **`macOS 14.0` (Sonoma)**.
3. **Default Shortcut Trigger Mode:** **Press to toggle** (configurable to **Hold to talk** during onboarding and in Settings).
4. **Default Global Hotkey:** **`⌥ Space`** (with presets including `Right Command`, `Fn` / Globe, `Right Option`, and custom shortcut recording).
5. **Cancellation / Fallback Clipboard Behavior:** If dictated text cannot be pasted (e.g., Accessibility unavailable), or if the user presses `Esc` to cancel after speech has been transcribed / during insertion, Hush copies the text directly to `NSPasteboard.general` so nothing is lost.
6. **Dock Visibility Preference:** Keep **`.regular`** (Dock icon visible) by default in V1 for predictable `⌘Q` and window recovery.
7. **Filler-Word Cleanup Default:** **ON by default** (toggleable in Settings) alongside deterministic punctuation/spacing cleanup.
8. **Source License:** **MIT License**.

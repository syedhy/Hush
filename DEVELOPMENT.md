# Hush — Development & Environment Guide

**Status:** Active Development — Implemented v0.1.0 (historical Phase 0 baseline measurements below; key defaults updated to match current codebase)

---

## 1. Observed Local Environment & Hardware Baseline

Audited directly on this machine prior to initialization:

| Category | Observed Value |
|---|---|
| **OS** | `macOS 27.2.1` (Build `26B131`) |
| **Architecture & CPU** | `arm64` — `Apple M3` (`8` cores / `hw.ncpu = 8`) |
| **Unified Memory** | `16 GiB` (`17,179,869,184` bytes) |
| **Disk Capacity** | `/System/Volumes/Data` (`/dev/disk3s5`): `460 Gi` total, `366 Gi` used, **`71 Gi` available** (`84%` capacity) |
| **Xcode & SDK** | `/Applications/Xcode.app/Contents/Developer` — **`Xcode 27.3`** (`27C47`), **`macOS 27.3` SDK** (`MacOSX27.3.sdk`) |
| **Swift Toolchain** | **`Apple Swift version 6.4.4`** (`swift-driver 1.168.6`, target `arm64-apple-macosx27.2.0`) |
| **Project / CLI Tools** | `xcodegen` **`2.45.4`** (`/opt/homebrew/bin/xcodegen`), `git` `2.55.0`, `gh` **`2.93.0`**, `brew` `6.0.15-130-g368c813`, `python3` `3.14.6`, `uv` `0.12.1`, `pkg-config` `3.0.4`, `ffmpeg` `8.0.1` |
| **Optional Tools Absent** | `cmake`, `swiftlint`, `swiftformat`, `xcbeautify`, `ninja` (none required by FluidAudio/CoreML) |
| **Code Signing Identity** | `1` valid **`Apple Development`** signing identity present in keychain |
| **Audio Inputs Detected** | `MacBook Air Microphone` (default, 1 ch, 48 kHz), `BlackHole 2ch` (virtual, 2 ch, 48 kHz), `Hyder’s iPhone Microphone` |
| **Global Git Config** | `init.defaultbranch=main`, `credential.helper=osxkeychain`, user identity configured |

---

## 2. Pre-Phase-1 Xcode Setup Requirement (Action Needed Before Building)

During the Phase 0 audit, two Xcode toolchain items were observed:

1. **Xcode 27.3 First-Launch / License State (`exit 69`):**
   - `xcodebuild -checkFirstLaunchStatus` exited with status **`69`**.
   - `/Library/Preferences/com.apple.dt.Xcode` currently records `IDEXcodeVersionForAgreedToGMLicense = "27.0"` (`licenseID = EA2002`), whereas `/Applications/Xcode.app` is **`27.3`** (`/Applications/Xcode.app/Contents/Resources/Packages` modified Dec 15 20:19).
   - Note: `swiftc -typecheck` succeeds (`exit 0`), but `xcodebuild` commands will block until first-launch setup completes.
2. **CoreSimulator / DVTCoreDeviceCore Notice:**
   - `xcodebuild -list` logged a `DVTCoreDeviceCore` symbol mismatch and `CoreSimulator` out-of-date (`1171.7.0` vs `1215.3.0`, simulator support disabled).
   - Because **Hush targets macOS (`arm64`) only**, iOS/watchOS/tvOS/visionOS simulators are not needed for Hush builds or tests, though Xcode's CoreSimulator component can be updated via `xcodebuild -downloadPlatform iOS` or Xcode Settings -> Components if desired for other projects.

### Required Pre-Phase-1 Command
Run the following interactively as an administrator before Phase 1 starts:

```zsh
sudo xcodebuild -runFirstLaunch
```

Then confirm exit status `0`:

```zsh
xcodebuild -checkFirstLaunchStatus && echo "Xcode ready"
```

---

## 3. Planned Phase 1 Project Structure & Build System

> **Note:** Phase 0 strictly forbids generating code, `Package.swift`, `project.yml`, or `.xcodeproj` files. The layout below documents the planned Phase 1 architecture to be generated after user approval.

### Why `XcodeGen` + Local Swift 6.2 Shim Package (`traits: []`)
1. **XcodeGen (`2.45.4` installed):** Generates a deterministic, clean `Hush.xcodeproj` from `project.yml` so Xcode bundle settings, `Info.plist`, Hardened Runtime entitlements, and asset catalogs stay version-controlled without hand-merging `.pbxproj` diffs.
2. **Swift 6.2+ Package Trait Shim (`FluidAudioShim`):**
   - FluidAudio (`e2097ea` / `0.18.7`) provides `Package.swift` (`// swift-tools-version: 6.0`) and `Package@swift-6.2.swift` (`// swift-tools-version: 6.2`).
   - On `< 6.2` manifests or default traits, FluidAudio unconditionally links `LuxTtsG2pResources` (which contains **GPL-3.0-or-later** `eSpeak NG` and **CC-BY-SA-4.0** `FrequencyWords` data files) and `NemoTextProcessing` (~49 MB zip / ~8 MB per architecture slice).
   - Wrapping FluidAudio in a tiny local Swift 6.2 package (`Packages/FluidAudioShim/Package.swift` with `// swift-tools-version: 6.2` and `.package(url: "https://github.com/FluidInference/FluidAudio.git", ..., traits: [])`) guarantees **only ASR + Silero VAD** subsystems are linked—per FluidAudio's own `Documentation/ASR/PostProcessing.md` recommendation for `.xcodeproj` targets—stripping `TTS` (GPL/CC-BY-SA G2P resources), `NemoTextProcessing`, and `Diarizer`.
   - When Phase 1 builds `Hush.app`, verify `Hush.app/Contents/Resources/` contains **zero** `LuxTts` / `luxtts_en_us_*` files.

### Planned Directory Layout (Phase 1 Target)

```text
Hush/
├── PRD.md
├── ARCHITECTURE.md
├── DEVELOPMENT.md
├── project.yml                         # Planned Phase 1 XcodeGen manifest
├── Packages/
│   └── FluidAudioShim/                 # Planned Swift 6.2 wrapper (traits: [])
│       ├── Package.swift
│       └── Sources/FluidAudioShim/Reexport.swift
├── Hush/
│   ├── App/                            # HushApp, AppDelegate, StatusBarController
│   ├── Core/
│   │   ├── Audio/                      # AudioCaptureService
│   │   ├── Coordinator/                # DictationCoordinator
│   │   ├── History/                    # HistoryStore (atomic JSON <= 50 + optional .wav clips)
│   │   ├── Input/                      # HotkeyService, TextInsertionService
│   │   ├── Models/                     # ModelManager, ModelManifest
│   │   ├── Permissions/                # PermissionsService
│   │   ├── Settings/                   # SettingsStore
│   │   ├── Speech/                     # SpeechEngine, FluidAudioSpeechEngine
│   │   └── TextProcessing/             # TextProcessingEngine, DeterministicTextProcessor
│   ├── UI/
│   │   ├── HUD/                        # FloatingHUDPanel (NSPanel), HUDView
│   │   ├── MainWindow/                 # Onboarding, History, SystemCheck
│   │   └── Settings/                   # SettingsView
│   └── Resources/
│       ├── Info.plist                  # NSMicrophoneUsageDescription
│       └── Hush.entitlements           # com.apple.security.device.audio-input = true
└── HushTests/                          # Planned unit/integration tests
```

---

## 4. Code Signing, Entitlements & TCC Debugging

### 4.1 Debug Signing Requirement (`Apple Development` Certificate)
- **NEVER use ad-hoc (`Sign to Run Locally` / `codesign -s -`) signing during active Hush development.**
- **Why:** Ad-hoc signatures bind macOS TCC permissions (Accessibility `kTCCServiceAccessibility`, Input Monitoring `kTCCServiceListenEvent`) to the executable's **CDHash**. Every incremental Xcode rebuild changes the CDHash, causing `AXIsProcessTrusted()` and `CGPreflightListenEventAccess()` to silently return **`false`** even while System Settings still shows Hush toggled ON.
- **Required Phase 1 Debug Configuration:**
  - Configure `project.yml` Debug builds with `CODE_SIGN_STYLE: Automatic` (or explicit **`Apple Development`** identity using the valid identity already present in the keychain) and a fixed bundle identifier (e.g., `com.hyder.Hush` or similar chosen in Phase 1).
  - Keep **App Sandbox OFF** and **Hardened Runtime ON** (`ENABLE_HARDENED_RUNTIME: YES`) in both Debug and Release so Debug accurately mirrors production TCC behavior.
  - Entitlements contain **only**:
    - `com.apple.security.device.audio-input`: `true`
  - `Info.plist` contains:
    - `NSMicrophoneUsageDescription` (clear user-facing explanation).

### 4.2 Release Distribution Signing
- Release builds must be signed with **`Developer ID Application`**, `ENABLE_HARDENED_RUNTIME = YES` (`--options runtime --timestamp`), packaged in `.dmg` / `.zip`, and notarized via `xcrun notarytool` + `xcrun stapler`.

### 4.3 TCC Reset & Signature Verification Troubleshooting
If Accessibility or Input Monitoring ever enters a stale state during development:

```zsh
# Inspect signing identity & Designated Requirement (should reference Team ID + Bundle ID, not cdhash)
codesign -dv --verbose=4 /path/to/Hush.app
codesign --display -r - /path/to/Hush.app

# Reset TCC entries for Hush's bundle ID
tccutil reset Accessibility com.hyder.Hush
tccutil reset ListenEvent com.hyder.Hush
tccutil reset Microphone com.hyder.Hush
```

If System Settings still shows a stale entry after `tccutil reset`, remove Hush using the **`-`** button in **System Settings -> Privacy & Security -> Accessibility**, rebuild, and re-grant once.

---

## 5. Model Cache Isolation & Storage

### Observed Pre-Existing Caches on This Machine
The Phase 0 audit found existing ML caches outside Hush:
- `~/Library/Application Support/FluidAudio/Models` (**`2.9G`**: `parakeet-v3` `1.2G`, `parakeet-v2` `1.1G`, `parakeet-tdt-0.6b-v2-coreml` `443M`, `parakeet-ctc-110m-coreml` `98M`, `speaker-diarization` `21M`)
- `~/.cache/huggingface` (**`5.5G`**)
- `~/Library/Developer/Xcode/DerivedData` (**`1.4G`**)
- `~/Library/Application Support/Hush` (**does not exist yet**)

### Hush Isolation Rules
1. **Dedicated App Cache:** Hush stores all downloaded/verified weights strictly in:
   ```text
   ~/Library/Application Support/Hush/Models/<model-id>/<pinned-sha>/
   ```
   Hush **must never** read from or write to `~/Library/Application Support/FluidAudio/Models/` directly, keeping user/app lifecycle, deletion, checksum verification, and Time Machine exclusions cleanly isolated.
2. **Offline Guard:** `ModelHub.offlineMode = true` is set at startup before invoking FluidAudio so FluidAudio never falls back to downloading into `FluidAudio/Models/`.
3. **Time Machine Exclusion:** `ModelManager` sets `URLResourceValues.isExcludedFromBackup = true` on `~/Library/Application Support/Hush/Models/`.
4. **Disk Budget Check:** With **`71 GiB` available** on `/System/Volumes/Data`, the `2.5x` disk preflight (~`1.6 GB` required for `632 MB` Parakeet Ultra staging + compiled CoreML expansion) has ample headroom.
5. **Local Pre-Seeding During Dev Testing (Optional):** While `ModelManager`'s custom downloader should be tested end-to-end against real pinned URLs and SHA-256 checks, developers can test offline loading quickly by verifying a staged local copy through `ModelManager`'s SHA-256 validator rather than bypassing checksum verification.

---

## 6. Planned Build, Run & Test Workflow (Phase 1+)

Once Phase 1 scaffolding (`project.yml`, `FluidAudioShim`, `Hush/`, `HushTests/`) is approved and generated:

```zsh
# 1. Generate Xcode project from project.yml
xcodegen generate

# 2. Build Debug (Apple Silicon arm64 only)
xcodebuild -project Hush.xcodeproj -scheme Hush -configuration Debug -destination 'platform=macOS,arch=arm64' build

# 3. Run unit & integration tests (no live mic hardware required for logic tests)
xcodebuild -project Hush.xcodeproj -scheme Hush -configuration Debug -destination 'platform=macOS,arch=arm64' test
```

### Recommended Test & QA Strategy for Phase 1+
- **Automated Deterministic Unit Tests (`HushTests`):**
  - `DeterministicTextProcessor`: whitespace collapsing, punctuation spacing, `<unk>` / `▁` stripping, filler toggle behavior.
  - `HistoryStore`: 50-entry cap (Favorites preserved), atomic JSON write/reload, corrupt JSON backup, optional `.wav` retention & pruning.
  - `ModelManager`: disk-space preflight rejection, `.partial` resume handling, SHA-256 mismatch rejection, `.mlmodelc` structural validation, `isExcludedFromBackup` verification.
  - `DictationCoordinator`: state transitions using a mock `SpeechEngine` + mock `TextInsertionService` (short tap `< 0.3s`, `Esc` cancel, silent PCM rejection, Accessibility denied clipboard fallback).
  - `AudioCaptureService`: `AVAudioConverter` resampling tests using synthetic 48 kHz sine/PCM fixtures (or `BlackHole 2ch` virtual device if running local audio routing QA).
- **Manual System Integration Checklist (Required on macOS Hardware):**
  1. `⌘W` hides main window while menu-bar `NSStatusItem` & global **`⌥ Space`** (toggle/hold) keep working; Dock click reopens window; `⌘Q` exits cleanly when not kept running in menu bar.
  2. Non-activating `FloatingHUDPanel` displays across Spaces and full-screen apps without stealing focus from target editors/terminals.
  3. Layout-aware `⌘V` inserts cleanly in TextEdit, Safari/Chrome, VS Code/Electron, and Terminal.app (including on Dvorak layout) and restores prior text/image clipboard without leaving transient entries in clipboard history.
  4. AirPods / Bluetooth input test verifies *Arming* -> *Listening* transition without clipping opening syllables and restores A2DP playback immediately upon release.
  5. Revoked Accessibility triggers *"Copied to clipboard — press ⌘V to paste"* HUD notice; focused password fields (`AXSecureTextField` / `IsSecureEventInputEnabled`) are never auto-pasted into.
  6. Verify built `.app/Contents/Resources/` contains zero `LuxTts` GPL/CC-BY-SA assets.

---

## 7. Phase 0 -> Phase 1 Readiness Checklist

- [x] Phase 0 environment audit completed (`env-auditor`).
- [x] Snaply & Handy research completed (`handy-researcher`).
- [x] FluidAudio, Parakeet, Silero VAD, licensing & macOS native API research completed (`speech-researcher`, `macos-researcher`).
- [x] `PRD.md`, `ARCHITECTURE.md`, and `DEVELOPMENT.md` authored and internally consistent.
- [x] Git repository initialized on branch `main` in `/Users/hyder/Documents/Projects/Mac Apps/Hush`.
- [ ] **User Approval:** User reviews and signs off on Open Decisions (`PRD.md` §7 / `ARCHITECTURE.md` §11).
- [ ] **User Pre-Phase-1 Xcode Action:** User runs `sudo xcodebuild -runFirstLaunch` so `xcodebuild -checkFirstLaunchStatus` exits `0`.
- [ ] **Phase 1 Kickoff:** Scaffold `project.yml`, `FluidAudioShim`, `Hush/` source modules, and `HushTests/` per approved architecture.

<p align="center">
  <img src="Hush/Resources/Assets.xcassets/HushLogo.imageset/HushLogo@2x.png" alt="Hush Logo" width="140" />
</p>

<h1 align="center">Hush</h1>

<p align="center">
  <strong>Fast, private, on-device voice dictation for macOS.</strong><br />
  Speak naturally anywhere on your Mac — your audio never leaves your device.
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/macOS-14.0%2B-111827?style=for-the-badge&logo=apple&logoColor=white" />
  <img alt="Architecture" src="https://img.shields.io/badge/Apple_Silicon-arm64-3FA36C?style=for-the-badge" />
  <img alt="Swift" src="https://img.shields.io/badge/Swift-6.0-F05138?style=for-the-badge&logo=swift&logoColor=white" />
  <img alt="Privacy" src="https://img.shields.io/badge/100%25_Local-No_Cloud-F59E0B?style=for-the-badge" />
</p>

---

## Why Hush?

Hush is a lightweight, native macOS dictation app built around local CoreML speech models (**Parakeet** & **Phonon** via FluidAudio + **Silero VAD**) and optional on-device **Apple Intelligence** cleanup. No subscriptions, no remote servers, and nothing ever leaves your Mac.

### Features

- **Global Dictation Anywhere** — Press your customizable shortcut (default `⌥ Space`, **Press to toggle** or **Hold to talk**) in any app to start and finish dictating. Works even when the Hush window is closed or hidden in the menu bar.
- **Instant Paste (or Live Typing Toggle)** — **Live typing** is **off by default** for calm, uninterrupted dictation that pastes the full transcript when you finish. Turn it on in **Settings** to stream words straight to your cursor as you speak.
- **Guided First-Run Onboarding** — Step-by-step setup walks through Microphone, Accessibility, and Input Monitoring permissions, model download, shortcut testing, and Open at Login.
- **Cancel & Always Copy** — Press `Esc` anytime to stop and copy everything captured to your clipboard. Finished dictations are also copied to your clipboard and saved privately in **Recent** (up to 50 entries, with Favorites and optional local `.wav` playback).
- **Voice Editing Command** — Say **`"scratch that"`** to delete the last word (with a **Show original** toggle in Recent whenever a word was deleted).
- **Multiple Local Voice Models** — Download and switch between 6 verified on-device CoreML models right from **Audio & Models**, with a hardware-based **Recommended** badge for your Mac and a configurable **idle unload timeout** (default 5 minutes).
- **Custom Dictionary & Snippets** — Map spoken phrases to exact spellings (names, technical terms) or expand short triggers like `"my email"` into full text.
- **Drag-and-Drop Audio Transcription** — Drop local `.m4a`, `.wav`, `.mp3`, `.aiff`, `.caf`, `.flac`, `.aac`, or `.ogg` files anywhere onto the Hush window to transcribe them locally in memory.
- **Auto-Pause Media** — Optionally pause Spotify, Apple Music, or browser media while you dictate and resume when you finish.
- **Draggable Floating Pill** — Minimal, non-focus-stealing waveform pill you can drag anywhere on screen (plus a **Reset Position** button in Settings).
- **Background-Ready Menu Bar App** — Optional **Keep Running in Menu Bar** (closing or `⌘Q` hides the Dock icon while staying ready) and **Open at Login**.
- **Weekly Stats** — Lightweight local word count and estimated typing time saved on the Home screen.

---

## Keyboard Shortcuts

| Action | Default Shortcut |
| :--- | :--- |
| **Start / Finish dictation** | `⌥ Space` *(toggle or hold, customizable in Settings)* |
| **Cancel & copy to clipboard** | `Esc` *(passes through automatically when Spotlight/Raycast is open)* |
| **Quit completely** | Menu bar icon → **Quit Hush** |

---

## How to Build & Install (Xcode)

Because Hush isn't distributed on the Mac App Store yet, you can build and install it directly on your Mac in a few minutes.

### Prerequisites

- A Mac with **Apple Silicon** (`M1` / `M2` / `M3` / `M4` or later)
- **macOS 14.0 (Sonoma)** or later *(Compact Multilingual & Phonon 2.5 ANE require macOS 15+; Apple Intelligence context correction requires macOS 26+)*
- **Xcode 27.3+** with Swift **6.2+** toolchain *(required by `Packages/FluidAudioShim` to strip optional GPL/CC-BY-SA TTS resources via Swift package traits)*
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`)

### Step-by-Step Build

1. **Clone the repository**
   ```bash
   git clone https://github.com/syedhy/Hush.git
   cd Hush
   ```

2. **Generate the Xcode project**
   ```bash
   xcodegen generate
   ```

3. **Open in Xcode**
   ```bash
   open Hush.xcodeproj
   ```

4. **Configure Signing**
   - Select the **Hush** project in the left navigator.
   - Open the **Hush** target → **Signing & Capabilities**.
   - Select your own **Team** (a free personal Apple ID team works fine for local builds).
   - If Xcode reports a bundle identifier conflict, change `PRODUCT_BUNDLE_IDENTIFIER` to something unique (e.g., `com.yourname.Hush`).

5. **Build & Run (or Install to `/Applications`)**
   - Select the **Hush** scheme and **My Mac** destination, then press `⌘R` to run directly.
   - To install into `/Applications/Hush.app` via the command line:
     ```bash
     xcodebuild -project Hush.xcodeproj -scheme Hush -configuration Release -derivedDataPath /tmp/HushReleaseBuild build
     rm -rf /Applications/Hush.app
     ditto /tmp/HushReleaseBuild/Build/Products/Release/Hush.app /Applications/Hush.app
     rm -rf /tmp/HushReleaseBuild
     open -a /Applications/Hush.app
     ```

6. **Grant macOS Permissions**
   When prompted (or from **Home → Permissions** / **System Settings → Privacy & Security**), enable:
   - **Microphone** — required to hear your voice.
   - **Accessibility** — required to insert text into other apps.
   - **Input Monitoring** — required for global shortcut capture in the background.
   - **Automation** *(optional)* — only requested if you turn on **Auto-Pause Media**.

7. **Download a Local Voice Model**
   - Open **Audio & Models** in Hush.
   - Click **Download** on the **Recommended** model (e.g., *Ultra Accurate*, *Fast English*, or *Multilingual*).
   - Once installed, Hush works completely offline.

---

## Local Voice Models

| Friendly Name | Model | Size | Languages | Min macOS |
| :--- | :--- | ---: | :--- | :---: |
| **Ultra Accurate** | Parakeet Ultra | 632 MB | 25 European languages | 14+ |
| **Phonon 2.5 (ANE)** | Phonon 2.5 Multilingual | 358 MB | 25 European languages | 15+ |
| **Fast English** | Parakeet 0.6B v2 | 464 MB | English | 14+ |
| **Multilingual** | Parakeet 0.6B v3 | 483 MB | 25 European languages | 14+ |
| **Compact Multilingual** | Parakeet Redux | 220 MB | 25 European languages | 15+ |
| **Lightning Lite** | Parakeet 110M | 227 MB | English | 14+ |

All models run strictly locally via CoreML on the Apple Neural Engine.

---

## Privacy

- **100% local audio & optional recording retention** — by default, recent dictations keep local 16 kHz mono `.wav` clips for **2 weeks** in `~/Library/Application Support/Hush/recordings/` (starred **Favorites** are kept until unfavorited or deleted) so you can replay or re-transcribe them. Change this anytime in **Settings → Keep recordings** (including **Don't save audio** to discard audio immediately after transcription).
- **Zero cloud uploads** — speech recognition runs offline (`ModelHub.offlineMode = true`).
- **Local-only history, stats & vocabulary** — stored inside `~/Library/Application Support/Hush/` (`history.json`, `stats.json`, `vocabulary.json`, and optional `recordings/`). Model weights live in `~/Library/Application Support/Hush/Models/` (excluded from Time Machine backups).

---

## Development

Run the full unit test suite:

```bash
xcodegen generate
xcodebuild -project Hush.xcodeproj -scheme Hush -configuration Debug -destination 'platform=macOS,arch=arm64' test
```

## License

Released under the **[MIT License](LICENSE)** (Copyright © 2026 Syed Hyder). Built by [@syedhy](https://github.com/syedhy). Model weights carry their respective upstream licenses (`CC-BY-4.0` for Parakeet, `MIT` for Silero VAD).

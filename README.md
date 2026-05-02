# MeetNote

MeetNote is a macOS menu bar app that turns every Google Meet into a structured Obsidian note — automatically, with no manual steps.

When you join a meeting, MeetNote detects it in your browser, starts recording system audio and your microphone in parallel, and waits. Once the meeting ends, it sends the audio to OpenAI Whisper for transcription, feeds the transcript to Claude (or GPT), and writes a clean Markdown note to your Obsidian vault. The whole pipeline runs in the background; you stay focused on the meeting itself.

It also supports optional screen recording to capture slide content, per-speaker transcription by keeping mic and system audio on separate tracks, and a manual import flow for processing recordings you already have on disk.

## Screenshots

<p align="center">
  <img src="docs/images/menu-bar-idle.png" alt="Menu bar popover — idle, with recent meetings" width="360">
  &nbsp;&nbsp;
  <img src="docs/images/menu-bar-recording.png" alt="Menu bar popover — recording in progress" width="360">
</p>
<p align="center"><em>Menu bar popover — idle (left) and recording (right, with Mic / System / Screen capture indicators)</em></p>

<p align="center">
  <img src="docs/images/settings.png" alt="Settings window" width="640">
</p>
<p align="center"><em>Settings — API keys, notes provider, transcription, and save destination</em></p>

## Features

- **Auto-detect** Google Meet in Chrome, Safari, Arc, or Brave — no click required to start
- **Dual-track recording** — mic and system audio captured separately for per-speaker transcription
- **Optional screen capture** — records at 5 fps and sends screenshots to the notes AI for slide-aware summaries
- **Whisper transcription** with auto-detect for Thai and English (or force a language)
- **AI note generation** via Claude (Anthropic) or GPT (OpenAI) — pick your preferred model
- **Obsidian integration** — writes `Meetings/YYYY-MM-DD HH.mm - Meeting.md` directly to your vault
- **Global shortcut** (⌃⇧R) for manual start/stop from anywhere
- **Menu bar only** — no Dock icon, lives quietly out of the way

## Requirements

- macOS 13.0 (Ventura) or later
- Xcode 15+ to build
- OpenAI API key (for Whisper)
- Anthropic API key (for Claude meeting notes)
- Obsidian vault folder path

## Setup

### Option 1: Using XcodeGen (recommended)

```bash
cd MeetingNoteTools
brew install xcodegen
xcodegen generate
open MeetNote.xcodeproj
```

### Option 2: Manual Xcode Project

1. Open Xcode → Create New Project → macOS App
2. Product Name: `MeetNote`, Interface: SwiftUI, Language: Swift
3. Minimum Deployment: macOS 13.0
4. Delete the generated `ContentView.swift`
5. Drag all files from `MeetNote/` folder into the project
6. Replace `Info.plist` and `MeetNote.entitlements` with the ones from `Config/`
7. Add dependency: `KeyboardShortcuts` (via Swift Package Manager)
   - File → Add Package Dependencies
   - URL: `https://github.com/sindresorhus/KeyboardShortcuts`

### Configure Entitlements

In the target's "Signing & Capabilities" tab:
- ✅ App Sandbox (or disable for simplicity during dev)
- ✅ Audio Input
- ✅ Outgoing Connections (Client)
- ✅ User Selected File (Read/Write) — for Obsidian vault access
- ✅ Apple Events — for browser automation

### First Run

1. Launch MeetNote → menu bar icon appears
2. Click the icon → **Settings**
3. Paste your OpenAI API key and Anthropic API key
4. Click **Choose Vault…** and select your Obsidian vault folder
5. Optionally configure the global shortcut
6. **Grant permissions** when prompted:
   - Screen Recording (for system audio)
   - Microphone
   - Automation (for browser detection)

## Usage

### Automatic Mode
Just join a Google Meet in your browser — MeetNote detects it and shows a "Meeting detected" prompt. Click **Start Recording**.

### Manual Mode
Press the global shortcut (⌃⇧R) anywhere to toggle recording.

When you stop recording:
1. Audio is saved to a temp file
2. Uploaded to Whisper API for transcription
3. Claude generates structured notes
4. Markdown file is written to your Obsidian vault under `Meetings/YYYY-MM-DD - HH.mm.md`

## Project Structure

```
MeetNote/
├── App/
│   └── AppState.swift           # Central ObservableObject
├── Models/
│   ├── Meeting.swift             # Meeting data model
│   └── AppSettings.swift         # UserDefaults wrapper
├── Monitors/
│   ├── MeetingDetector.swift     # Browser tab detection
│   └── AudioRecorder.swift       # ScreenCaptureKit + AVAudioEngine
├── Services/
│   ├── WhisperService.swift      # OpenAI transcription
│   ├── ClaudeService.swift       # Anthropic note generation
│   ├── ObsidianService.swift     # Vault file writing
│   └── KeychainHelper.swift      # Secure API key storage
├── UI/
│   ├── MenuBarView.swift         # Popover UI
│   ├── SettingsView.swift        # Settings window
│   ├── Theme.swift               # Design tokens
│   └── Components/
│       ├── RecordButton.swift
│       ├── StatusIndicator.swift
│       └── GradientCard.swift
└── MeetNoteApp.swift             # App entry point
```

## Troubleshooting

**"No audio recorded"**
→ Grant Screen Recording permission in System Settings → Privacy & Security

**"Can't detect Google Meet"**
→ Grant Automation permission for your browser (System Settings → Privacy → Automation)

**"API error 401"**
→ Check API keys in Settings

**Whisper 25MB limit**
→ Recording uses 32kbps AAC mono, which fits ~100 min. Longer meetings are auto-chunked.

## License

MIT — do whatever you want.

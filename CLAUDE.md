# MeetNote

macOS menu bar app ที่ตรวจจับ Google Meet อัตโนมัติ → อัด system audio + mic → ถอดเสียงด้วย Whisper → สรุปด้วย Claude → เซฟเป็น Markdown ไปที่ Obsidian vault

## Stack & Build

- **Swift 5.9 / SwiftUI**, macOS 13+, `LSUIElement = true` (menu bar only, ไม่มี Dock icon)
- **Project generation ผ่าน XcodeGen** — `project.yml` คือ source of truth. แก้ structure/entitlements/bundle settings ที่นั่น **ไม่ใช่** ใน `.xcodeproj`
- Regenerate หลังแก้ source layout หรือ `project.yml`:
  ```bash
  xcodegen generate
  ```
- Dependency เดียว: `KeyboardShortcuts` (SPM) สำหรับ global hotkey ⌃⇧R

## Architecture

```
MeetNoteApp (entry, MenuBarExtra + Settings Window)
    └── AppState (@MainActor, shared singleton) — state machine + orchestrator
          ├── MeetingDetector   — polls browser tabs via AppleScript (5s interval)
          ├── AudioRecorder     — ScreenCaptureKit (system) + AVCaptureSession (mic)
          ├── WhisperService    — OpenAI transcription, auto-chunks >24MB
          ├── ClaudeService     — Anthropic Messages API, generates markdown notes
          └── ObsidianService   — writes .md to vault/Meetings/
```

State เดินเป็น `idle → detecting → recording → processing → idle` (ดู `RecordingState` ใน `AppState.swift`)

## Non-obvious constraints

- **App Sandbox ปิด** (`com.apple.security.app-sandbox: false`) — จำเป็นเพราะต้อง AppleScript browsers + เขียน Obsidian vault นอก container. อย่าเปิด sandbox โดยไม่ rework path access ทั้งหมด
- **ScreenCaptureKit จับ system audio ได้เฉพาะเมื่อ user allow Screen Recording** — ถ้า permission ไม่ผ่าน `SCShareableContent` จะ throw. error handling แมพไปที่ `AudioRecorderError.screenCaptureUnavailable`
- **System + mic อัดเป็นไฟล์แยก** (`system.m4a` / `mic.m4a`) แล้วค่อย merge เป็น parallel tracks ผ่าน `AVMutableComposition` ตอน stop — ไม่ได้ mix เป็น track เดียว
- **Whisper 25MB hard limit** — `WhisperService` ใช้ threshold 24MB แล้ว chunk ทุก 10 นาทีด้วย `AVAssetExportSession`. bitrate 64kbps AAC ทำให้ ~28MB/ชม. ต่อ track
- **Google Meet URL ต้อง match regex** `meet\.google\.com/[a-z]{3,4}-[a-z]{4}-[a-z]{3,4}` — landing page (`meet.google.com/`) ถูก exclude เพื่อไม่ให้ trigger detection ผิด
- **API keys เก็บใน Keychain** ผ่าน `KeychainHelper` ไม่ใช่ UserDefaults. UserDefaults เก็บแค่ settings อื่น (vault path, toggles, model name)
- **Browser detection** ใช้ AppleScript (`NSAppleScript`) poll ทุก 5s — ต้องขอ Automation permission ต่อ browser. ถ้า error → return nil เงียบ ๆ (ไม่ถือว่า fail)
- **Claude model default**: `claude-sonnet-4-5` (hardcoded ใน `AppSettings.swift:69` และ `ClaudeService.swift:25`). ถ้าต้องอัปเดตโมเดล เปลี่ยนทั้งสองที่หรือจะดีกว่าถ้า refactor ให้อ่านจาก settings ที่เดียว
- **Prompt สั่งให้ Claude detect language เอง** (Thai/English) — อย่า hardcode ภาษาใน `ClaudeService.buildPrompt`

## File layout (สำคัญ)

- `MeetNote/App/AppState.swift` — state machine. แก้ recording flow ที่นี่
- `MeetNote/Monitors/AudioRecorder.swift` — ส่วนเทคนิคที่สุด. ระวัง `@MainActor` isolation กับ SCStream callbacks (ใช้ `Task { @MainActor in ... }` hop)
- `MeetNote/Services/*.swift` — 4 services แยกกัน: Whisper, Claude, Obsidian, Keychain. แต่ละตัว stateless ยกเว้น `KeychainHelper` (singleton)
- `MeetNote/UI/Theme.swift` — design tokens. อย่า hardcode color/spacing ใน view ใช้ `Theme.Colors.*` / `Theme.Spacing.*`

## Output format

Meeting notes ถูกเขียนเป็น `Meetings/YYYY-MM-DD HH.mm - Meeting.md` พร้อม YAML frontmatter (created/ended/duration/source) + transcript เต็มใน `<details>` block ท้ายไฟล์

## Commands

```bash
./setup.sh              # xcodegen + open Xcode
xcodegen generate       # regen project only
open MeetNote.xcodeproj # manual open
```

Build/Run/Test ทำใน Xcode (⌘R / ⌘U) — ยังไม่มี command-line test runner

## เวลาต้อง debug

- "No audio recorded" → เช็ค Screen Recording permission + ว่า `SCShareableContent` return display ได้
- "Can't detect Google Meet" → เช็ค Automation permission ของ browser (System Settings → Privacy → Automation)
- "API error 401" → key ว่างหรือผิด (เก็บใน Keychain ดูจาก Settings UI)
- Whisper timeout/413 → ไฟล์เกิน 24MB แต่ chunking fail — ดู log `Transcribed chunk X/Y`

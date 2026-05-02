# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# MeetNote

macOS menu bar app ที่ตรวจจับ Google Meet อัตโนมัติ → อัด system audio + mic (+ optional screen video) → ถอดเสียงด้วย Whisper → สรุปด้วย Claude หรือ GPT → เซฟเป็น Markdown ไป Obsidian และ/หรือ Notion

## Stack & Build

- **Swift 5.9 / SwiftUI**, macOS 13+, `LSUIElement = true` (menu bar only, ไม่มี Dock icon)
- **Project generation ผ่าน XcodeGen** — `project.yml` คือ source of truth. แก้ structure/entitlements/bundle settings ที่นั่น **ไม่ใช่** ใน `.xcodeproj`
- Regenerate หลังแก้ source layout หรือ `project.yml`:
  ```bash
  xcodegen generate
  ```
- Dependency เดียว: `KeyboardShortcuts` (SPM) สำหรับ global hotkey ⌃⇧R

## Commands

```bash
./setup.sh              # xcodegen + open Xcode (interactive setup, ครั้งแรก)
./run.sh                # xcodegen (ถ้ายังไม่มี) + xcodebuild Debug + open .app — สำหรับ iterate โดยไม่เปิด Xcode
xcodegen generate       # regen project only
open MeetNote.xcodeproj # manual open
```

Build/Run/Test ใน Xcode (⌘R / ⌘U) ก็ได้ — ยังไม่มี command-line test runner

## Architecture

```
MeetNoteApp (entry, MenuBarExtra + Settings/History windows)
    └── AppState (@MainActor, shared singleton) — state machine + orchestrator
          ├── MeetingDetector   — polls browser tabs via AppleScript (5s interval)
          ├── AudioRecorder     — ScreenCaptureKit (system audio + optional video) + AVCaptureSession (mic)
          ├── WhisperService    — OpenAI transcription, auto-chunks >24MB
          ├── NotesService (protocol)
          │     ├── ClaudeService       — Anthropic Messages API
          │     └── OpenAINotesService  — chat completions OR /v1/responses (GPT-5)
          ├── VideoSampler      — extracts frames from screen recording (fixed-interval หรือ slide-change pHash)
          ├── ObsidianService   — writes .md to <vault>/<subfolder>/
          ├── NotionService     — POSTs blocks to a Notion database
          ├── KeychainHelper    — singleton, secure API-key storage
          └── AppLogger         — singleton, tagged logging (ใช้ทั่ว project)
```

`recordingState` มี `idle / detecting / recording / processing / error`. ตัว `processing` เดิน *ก่อน* stop เสร็จแล้วรีบกลับเป็น `idle`/`detecting` ทันที — งานหนัก (transcribe → notes → save) เดินต่อใน **ProcessingJob queue** แยก (ดู `processingJobs` array ใน `AppState`). ถ้า user stop หลายๆ meeting ติดกัน job จะคิวต่อกันและ drain แบบ sequential ผ่าน `drainQueue()`. แต่ละ job จะมี `JobStatus` (`queued / transcribing / samplingFrames / generatingNotes / savingToObsidian / savingToNotion / failed`) ที่ UI โชว์ใน HistoryView พร้อมปุ่ม retry/dismiss

## Non-obvious constraints

- **App Sandbox ปิด** (`com.apple.security.app-sandbox: false`) — จำเป็นเพราะต้อง AppleScript browsers + เขียน Obsidian vault นอก container. อย่าเปิด sandbox โดยไม่ rework path access ทั้งหมด
- **ScreenCaptureKit จับ system audio (และ video) ได้เฉพาะเมื่อ user allow Screen Recording** — ถ้า permission ไม่ผ่าน `SCShareableContent` จะ throw. Error ถูกแมพไป `AudioRecorderError.screenCaptureUnavailable` → `RecordingError.screenRecordingDenied` ที่ UI โชว์ปุ่มเปิด System Settings และปุ่ม "Reset Permissions" ที่รัน `tccutil reset All <bundleID>`
- **System + mic อัดเป็นไฟล์แยก** (`system.m4a` / `mic.m4a`) แล้ว merge เป็น parallel tracks ผ่าน `AVMutableComposition` ตอน stop — ไม่ได้ mix เป็น track เดียว. **เวลาทั้งสอง track มีอยู่ AppState จะ transcribe แยกกันแบบ parallel** แล้วใส่ label `[You]` (mic) / `[Others]` (system) ผ่าน `TranscriptFormatter.buildLabeledTranscript` ก่อนส่งให้ notes model — model จึง attribute action item / quote ได้ถูกคน. Label ห้าม echo ออกมาในผลลัพธ์ (ระบุไว้ใน prompt)
- **Empty transcript guard**: ถ้า labeled transcript ว่าง (เช่น recording เงียบสนิท) เราหยุดที่ตรงนั้นและ mark job เป็น failed — ห้ามส่ง empty string ให้ notes model เพราะ model จะ hallucinate การประชุมที่ไม่เคยเกิด
- **Whisper 25MB hard limit** — `WhisperService` ใช้ threshold 24MB แล้ว chunk ทุก 10 นาทีด้วย `AVAssetExportSession`. bitrate 64kbps AAC ทำให้ ~28MB/ชม. ต่อ track
- **Google Meet URL ต้อง match regex** `meet\.google\.com/[a-z]{3,4}-[a-z]{4}-[a-z]{3,4}` — landing page (`meet.google.com/`) ถูก exclude เพื่อไม่ให้ trigger detection ผิด
- **API keys (OpenAI / Anthropic / Notion) เก็บใน Keychain** ผ่าน `KeychainHelper` ไม่ใช่ UserDefaults. UserDefaults เก็บ settings อื่น (vault path, subfolder, model names, toggles, video sampling mode/interval, save destination, notion DB id ฯลฯ — ดู `AppSettings.Keys`)
- **Browser detection** ใช้ AppleScript (`NSAppleScript`) poll ทุก 5s — ต้องขอ Automation permission ต่อ browser. ถ้า error → return nil เงียบ ๆ (ไม่ถือว่า fail)
- **Notes provider ทำเป็น `NotesService` protocol** — `ClaudeService` กับ `OpenAINotesService` conform ทั้งคู่. `AppState.processInBackground` เลือกตัวจาก `settings.notesProvider`. ถ้าจะเพิ่ม provider ใหม่ ให้ conform `NotesService` แล้ว wire ที่ switch case เดียว
- **OpenAI ใช้ 2 endpoint**: `gpt-5*` ไป `/v1/responses` (schema ใหม่, parse จาก `output_text` หรือ `output[].content[].text`); `gpt-4o*` และ legacy ไป `/v1/chat/completions`. **Vision support เฉพาะ `gpt-4o*` บน chat completions** — GPT-5 path จะ drop รูปทิ้งและ log warn. Claude รับรูปได้ทุกตัวแบบ image content block (base64 JPEG)
- **Default Claude model อยู่ที่ `AppSettings.swift` (`claudeModel` initializer) เท่านั้น** — `ClaudeService.generateNotes` รับ `model` เป็น parameter ไม่ hardcode แล้ว. เปลี่ยน default ที่ `AppSettings` ที่เดียวพอ
- **Prompt สั่งให้ model detect language เอง** (Thai/English) — อย่า hardcode ภาษา. Prompt อยู่ที่ `buildNotesPrompt` ใน `NotesService.swift` (shared ระหว่างสอง provider)
- **Save destination เป็น `.obsidian` / `.notion` / `.both`** — ถ้า `.both` Obsidian save ไปก่อน, Notion ถ้า fail จะแค่ log warn (ไม่ throw) เพราะ Obsidian ใช้ได้แล้ว. ถ้า Notion เป็นปลายทางเดียวและ fail → throw และ job เป็น failed
- **Notion 100-children limit ต่อ create page** — `NotionService` แตก blocks เป็น first batch (100) แล้ว PATCH `blocks/{id}/children` ทีละ 100 อันต่อๆ ไป. transcript toggle cap ที่ 90 lines (เกินก็ truncate พร้อม note ให้ดู Obsidian)
- **Optional screen recording** (เปิดผ่าน `captureScreenVideo` setting) — เซฟเป็น `.mp4` แล้ว `VideoSampler` ดึงเฟรมตอน processing. มี 2 mode: `fixedInterval` (ทุก N วิ) หรือ `slideChange` (8x8 average pHash + Hamming distance ≥ threshold). เฟรมถูกย่อ long-edge ≤ 1024px JPEG quality 0.75 และ cap ที่ 500 เฟรมต่อ meeting

## File layout (สำคัญ)

- `MeetNote/App/AppState.swift` — state machine + ProcessingJob queue + import flow + history persistence (`recent.json` ใน Application Support, atomic write, มี `FailableMeeting` per-item fallback ถ้า schema drift). ส่วนใหญ่ของ logic ทั้งแอปอยู่ที่นี่
- `MeetNote/Monitors/AudioRecorder.swift` — ส่วนเทคนิคที่สุด. ระวัง `@MainActor` isolation กับ SCStream callbacks (ใช้ `Task { @MainActor in ... }` hop)
- `MeetNote/Services/NotesService.swift` — protocol + shared `buildNotesPrompt` + `TranscriptFormatter` (mic/system merge และ `[You]`/`[Others]` labeling)
- `MeetNote/Services/{ClaudeService,OpenAINotesService,WhisperService,ObsidianService,NotionService,VideoSampler,APIKeyValidator,KeychainHelper,AppLogger}.swift` — แต่ละตัว stateless ยกเว้น `KeychainHelper` กับ `AppLogger` (singleton)
- `MeetNote/Models/{AppSettings,Meeting,SaveDestination,VideoSamplingMode}.swift` — `AppSettings` เป็น `@MainActor ObservableObject` ที่ wrap UserDefaults + Keychain. ทุก `didSet` log ผ่าน `AppLogger` (skip per-keystroke fields เพื่อไม่ spam log)
- `MeetNote/UI/Theme.swift` — design tokens. อย่า hardcode color/spacing ใน view ใช้ `Theme.Colors.*` / `Theme.Spacing.*`
- `MeetNote/UI/HistoryView.swift` — แสดง active jobs (พร้อม per-phase status) + recent meetings (พร้อม reveal/open file)

## Logging convention

ใช้ `AppLogger.shared.{info,warn,error}(message, tag: "Tag")` ทุกที่ — อย่า `print`. Tag ที่ใช้แล้ว: `App`, `AppState`, `Job`, `Settings`, `Claude`, `OpenAINotes`, `Whisper`, `Notion`, `Obsidian`, `VideoSampler`, `Permissions`, `Import`. สำหรับ HTTP call ใช้คู่ `logRequest` / `logResponse` / `logResponseError` เพื่อให้ได้ duration + status + body size อัตโนมัติ

## Output format

Obsidian: `Meetings/YYYY-MM-DD HH.mm - Meeting.md` พร้อม YAML frontmatter (created/ended/duration/source) + transcript เต็มใน `<details>` block ท้ายไฟล์

Notion: page ใน database ที่ตั้งค่าไว้ — title + heading/bullet/divider blocks (markdown → Notion blocks ผ่าน `NotionService.markdownToBlocks`) + toggle "Full Transcript"

## เวลาต้อง debug

- "No audio recorded" → เช็ค Screen Recording permission + ว่า `SCShareableContent` return display ได้. Settings → Permissions มีปุ่ม "Reset Permissions" ที่รัน `tccutil reset All`
- "Can't detect Google Meet" → เช็ค Automation permission ของ browser (System Settings → Privacy → Automation)
- "API error 401" → key ว่างหรือผิด (เก็บใน Keychain — เช็ค indicator ใน Settings UI; `APIKeyValidator` cache สถานะใน `AppState.{openAIKeyValidation,anthropicKeyValidation}`)
- Whisper timeout/413 → ไฟล์เกิน 24MB แต่ chunking fail — ดู log tag `Whisper` (`Transcribed chunk X/Y`)
- "GPT-5 404 / model not found" → org ต้อง verify ที่ platform.openai.com → Settings → Organization (Tier 1+). `OpenAINotesService` ตรวจ pattern นี้และต่อ message ให้แล้ว
- Notion failures (validation, missing parent) → log tag `Notion`, message ดึงมาจาก `error.message` ใน response envelope
- Job ค้างใน UI → ดู `processingJobs` (`Job <prefix>:` log lines โชว์ phase transitions พร้อม duration ของ phase ก่อนหน้า)

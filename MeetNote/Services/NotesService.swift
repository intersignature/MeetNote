import Foundation

enum NotesProvider: String, CaseIterable, Identifiable {
    case anthropic
    case openai

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .anthropic: return "Claude (Anthropic)"
        case .openai:    return "GPT (OpenAI)"
        }
    }
}

enum NotesError: LocalizedError {
    case missingAPIKey(provider: String)
    case invalidResponse
    case apiError(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider): return "\(provider) API key is missing. Add it in Settings."
        case .invalidResponse: return "Invalid response from notes provider."
        case .apiError(let code, let msg): return "Notes API error (\(code)): \(msg)"
        }
    }
}

protocol NotesService {
    func generateNotes(
        transcript: String,
        meetingTitle: String,
        apiKey: String,
        model: String,
        images: [Data],
        imageDetail: String
    ) async throws -> String
}

extension NotesService {
    /// Backwards-compatible overload for callers that don't use vision.
    func generateNotes(
        transcript: String,
        meetingTitle: String,
        apiKey: String,
        model: String
    ) async throws -> String {
        try await generateNotes(
            transcript: transcript,
            meetingTitle: meetingTitle,
            apiKey: apiKey,
            model: model,
            images: [],
            imageDetail: "low"
        )
    }
}

func buildNotesPrompt(transcript: String, meetingTitle: String, hasImages: Bool = false) -> String {
    """
    You are an expert meeting notes assistant. I will give you a raw transcript from a meeting. \
    Generate structured, actionable meeting notes in Markdown format.

    Speaker labels:
    - Lines prefixed with `[You]` are spoken by the user running this app (their microphone).
    - Lines prefixed with `[Others]` come from remote participants (system audio).
    - If the transcript has no such labels, treat all speakers as unknown.
    - Use these labels only as context for attribution — DO NOT echo the literal `[You]` / `[Others]` tags in your output.

    Requirements:
    - Detect the primary language of the transcript and write the notes in that same language (Thai or English).
    - Do NOT wrap the output in ```markdown fences — return raw markdown.
    - Use the EXACT structure below, including the emoji prefixes on each heading.
    - Keep heading levels as `##` (do not use `#` or `###`).
    - If a section has no content, write "_None identified._" under it (do not omit the section).

    ## 🗓️ Goals
    - Bullet list of the goals/objectives this meeting was trying to achieve. \
    Infer from context if not stated explicitly.

    ## 🎨 Brainstorm
    - Bullet list of ideas, suggestions, or exploratory thoughts raised during the meeting. \
    Capture rough ideas even if not finalized.

    ## 🗣️ Discussion topics

    | Time | Topic | Notes |
    | --- | --- | --- |
    | HH:MM | Topic name | Concise notes for this topic |

    (Use one row per discussion topic. If no timestamps are available in the transcript, leave the Time column blank but keep the column. \
    Use bullet points inside the Notes cell with `<br>• ` separators if multiple points belong to one topic.)

    ## ✅ Action items
    - [ ] Specific action — @assignee (if mentioned) — deadline (if mentioned)

    (Use GitHub-flavored checkboxes. Prefix the assignee with `@`. \
    For items the user committed to, prefer first-person phrasing based on `[You]` lines and use `@me`.)

    ## 🔃 Decisions
    - Decisions made during the meeting.

    ## 🗃️ Related info
    - Links, references, documents, tools, names, or any other context mentioned that would help \
    someone catching up later. Include notable quotes here if genuinely insightful, formatted as `> "quote" — speaker`.

    Be concise but thorough. Preserve technical terminology exactly as spoken. \
    If the transcript is unclear, note it rather than inventing content.
    \(hasImages ? """


    Screen captures are attached as images. They were taken at intervals during the meeting \
    to capture whatever was on screen (slides, shared documents, code, diagrams, etc.). \
    Use them to:
    - Identify slide titles, headings, bullet points, or key text visible on screen and \
    incorporate them into the relevant Discussion topics or Related info sections.
    - Extract URLs, filenames, version numbers, or proper nouns visible on screen that were \
    not clearly spoken in the transcript.
    - Reference diagrams, charts, or code shown on screen when clearly related to the discussion.
    If a screenshot is unclear or shows only participant cameras with no content, ignore it. \
    Do not invent details from ambiguous images.
    """ : "")

    Meeting title: \(meetingTitle)

    ---
    TRANSCRIPT:

    \(transcript)
    """
}

/// Utilities for combining per-track transcripts from the dual-channel
/// (mic + system audio) recording pipeline.
///
/// We transcribe each track independently so we can attribute lines to the
/// user (`[You]`) vs. other participants (`[Others]`). Whisper doesn't give
/// us word-level timestamps out of the simple JSON response, so we fall
/// back to coarse per-track interleaving: mic block first, then system
/// block. Claude/GPT still get a useful attribution signal even if the
/// ordering isn't sample-accurate.
enum TranscriptFormatter {
    /// User-facing transcript (no speaker tags). Shown in the notes file's
    /// `<details>` block and persisted on the Meeting record.
    static func mergeTranscripts(mic: String, system: String) -> String {
        let m = mic.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = system.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (m.isEmpty, s.isEmpty) {
        case (true, true):   return ""
        case (false, true):  return m
        case (true, false):  return s
        case (false, false): return "\(m)\n\n\(s)"
        }
    }

    /// Transcript fed to the notes model. Each non-empty track is wrapped
    /// in labeled blocks so the model can attribute action items / quotes.
    static func buildLabeledTranscript(mic: String, system: String) -> String {
        let m = mic.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = system.trimmingCharacters(in: .whitespacesAndNewlines)
        var blocks: [String] = []
        if !m.isEmpty { blocks.append("[You]\n\(m)") }
        if !s.isEmpty { blocks.append("[Others]\n\(s)") }
        return blocks.joined(separator: "\n\n")
    }
}

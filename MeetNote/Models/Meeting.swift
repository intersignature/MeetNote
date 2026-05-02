import Foundation

struct Meeting: Identifiable, Codable {
    let id: UUID
    var title: String
    let startedAt: Date
    var endedAt: Date?
    var duration: TimeInterval = 0
    var sourceURL: String?
    var audioFileURL: URL?
    var videoFileURL: URL?
    var transcript: String?
    var notes: String?
    var obsidianFileURL: URL?
    var notionPageURL: URL?

    init(
        id: UUID,
        title: String,
        startedAt: Date,
        endedAt: Date? = nil,
        duration: TimeInterval = 0,
        sourceURL: String? = nil,
        audioFileURL: URL? = nil,
        videoFileURL: URL? = nil,
        transcript: String? = nil,
        notes: String? = nil,
        obsidianFileURL: URL? = nil,
        notionPageURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.duration = duration
        self.sourceURL = sourceURL
        self.audioFileURL = audioFileURL
        self.videoFileURL = videoFileURL
        self.transcript = transcript
        self.notes = notes
        self.obsidianFileURL = obsidianFileURL
        self.notionPageURL = notionPageURL
    }

    // Synthesized Codable doesn't honor property defaults, so a missing
    // `duration` from older recent.json files would wipe the entire history
    // on decode. Default everything that could plausibly be absent.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.startedAt = try c.decode(Date.self, forKey: .startedAt)
        self.endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        self.duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        self.sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL)
        self.audioFileURL = try c.decodeIfPresent(URL.self, forKey: .audioFileURL)
        self.videoFileURL = try c.decodeIfPresent(URL.self, forKey: .videoFileURL)
        self.transcript = try c.decodeIfPresent(String.self, forKey: .transcript)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes)
        self.obsidianFileURL = try c.decodeIfPresent(URL.self, forKey: .obsidianFileURL)
        self.notionPageURL = try c.decodeIfPresent(URL.self, forKey: .notionPageURL)
    }

    var formattedDuration: String {
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        let seconds = Int(duration) % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    var displayDate: String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df.string(from: startedAt)
    }
}

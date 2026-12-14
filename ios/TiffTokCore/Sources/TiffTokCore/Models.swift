import Foundation

// Codable shapes for the API and the edit bundle (docs/ios.md). Snake_case keys are explicit.

/// One transcript word, encoded as [start, end, text, speaker].
public struct Word: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    public var speaker: String?

    public init(start: Double, end: Double, text: String, speaker: String? = nil) {
        self.start = start; self.end = end; self.text = text; self.speaker = speaker
    }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        start = try c.decode(Double.self)
        end = try c.decode(Double.self)
        text = try c.decode(String.self)
        if !c.isAtEnd, let s = try? c.decodeIfPresent(String.self) { speaker = s } else { speaker = nil }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(start)
        try c.encode(end)
        try c.encode(text)
        if let speaker { try c.encode(speaker) } else { try c.encodeNil() }
    }
}

public struct Shot: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var layout: String?
    public var speakers: [String]?
    public var framing: String?

    public init(start: Double, end: Double, layout: String? = nil, speakers: [String]? = nil, framing: String? = nil) {
        self.start = start; self.end = end; self.layout = layout; self.speakers = speakers; self.framing = framing
    }

    enum CodingKeys: String, CodingKey { case start, end, layout, speakers, framing }
}

public struct Clip: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var key: String?
    public var start: Double
    public var end: Double
    public var title: String
    public var hook: String?
    public var caption: String?
    public var category: String?
    public var score: Double?
    public var layout: String?
    public var reason: String?
    public var decision: String?
    public var renderStatus: String?
    public var renderError: String?
    public var version: Int?
    public var subtitleOverrides: [String: String]?
    public var shots: [Shot]?
    /// When the Reel was marked as posted (ISO 8601), nil when it wasn't.
    public var postedAt: String?

    public var duration: Double { max(0, end - start) }

    enum CodingKeys: String, CodingKey {
        case id, key, start, end, title, hook, caption, category, score, layout, reason, decision, version, shots
        case startS = "start_s"
        case endS = "end_s"
        case renderStatus = "render_status"
        case renderError = "render_error"
        case subtitleOverrides = "subtitle_overrides"
        case postedAt = "posted_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        // The API uses start_s/end_s, the bundle uses start/end.
        if let s = try c.decodeIfPresent(Double.self, forKey: .startS) {
            start = s
        } else {
            start = try c.decode(Double.self, forKey: .start)
        }
        if let e = try c.decodeIfPresent(Double.self, forKey: .endS) {
            end = e
        } else {
            end = try c.decode(Double.self, forKey: .end)
        }
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        hook = try c.decodeIfPresent(String.self, forKey: .hook)
        caption = try c.decodeIfPresent(String.self, forKey: .caption)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        score = try c.decodeIfPresent(Double.self, forKey: .score)
        layout = try c.decodeIfPresent(String.self, forKey: .layout)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        decision = try c.decodeIfPresent(String.self, forKey: .decision)
        renderStatus = try c.decodeIfPresent(String.self, forKey: .renderStatus)
        renderError = try c.decodeIfPresent(String.self, forKey: .renderError)
        version = try c.decodeIfPresent(Int.self, forKey: .version)
        subtitleOverrides = try c.decodeIfPresent([String: String].self, forKey: .subtitleOverrides)
        shots = try c.decodeIfPresent([Shot].self, forKey: .shots)
        postedAt = try c.decodeIfPresent(String.self, forKey: .postedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(key, forKey: .key)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(hook, forKey: .hook)
        try c.encodeIfPresent(caption, forKey: .caption)
        try c.encodeIfPresent(category, forKey: .category)
        try c.encodeIfPresent(score, forKey: .score)
        try c.encodeIfPresent(layout, forKey: .layout)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(decision, forKey: .decision)
        try c.encodeIfPresent(renderStatus, forKey: .renderStatus)
        try c.encodeIfPresent(renderError, forKey: .renderError)
        try c.encodeIfPresent(version, forKey: .version)
        try c.encodeIfPresent(subtitleOverrides, forKey: .subtitleOverrides)
        try c.encodeIfPresent(shots, forKey: .shots)
        try c.encodeIfPresent(postedAt, forKey: .postedAt)
    }
}

/// A row of GET /api/episodes.
public struct EpisodeSummary: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var status: String
    public var stage: String?
    public var error: String?
    public var createdAt: String?
    public var setupStatus: String?
    public var editStatus: String?
    public var clipCount: Int?
    public var sourceKind: String?
    public var showId: String?
    public var scriptStatus: String?
    /// The original recording was deleted from storage; finished clips are kept. Older servers omit it.
    public var sourceMissing: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, title, status, stage, error
        case sourceMissing = "source_missing"
        case scriptStatus = "script_status"
        case showId = "show_id"
        case createdAt = "created_at"
        case setupStatus = "setup_status"
        case editStatus = "edit_status"
        case clipCount = "clip_count"
        case sourceKind = "source_kind"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        status = try c.decode(String.self, forKey: .status)
        stage = try c.decodeIfPresent(String.self, forKey: .stage)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        setupStatus = try c.decodeIfPresent(String.self, forKey: .setupStatus)
        editStatus = try c.decodeIfPresent(String.self, forKey: .editStatus)
        clipCount = try c.decodeIfPresent(Int.self, forKey: .clipCount)
        sourceKind = try c.decodeIfPresent(String.self, forKey: .sourceKind)
        showId = try c.decodeIfPresent(String.self, forKey: .showId)
        scriptStatus = try c.decodeIfPresent(String.self, forKey: .scriptStatus)
        sourceMissing = try c.decodeIfPresent(Bool.self, forKey: .sourceMissing) ?? false
    }
}

/// The `episode` object of GET /api/episodes/:id.
public struct Episode: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var fileName: String?
    public var sizeBytes: Int?
    public var status: String
    public var stage: String?
    public var error: String?
    public var createdAt: String?
    public var updatedAt: String?
    public var setupStatus: String?
    public var editStatus: String?
    public var sourceKind: String?
    public var generation: Int?
    public var showId: String?
    public var scriptStatus: String?
    /// The original recording was deleted from storage; finished clips are kept. Older servers omit it.
    public var sourceMissing: Bool = false
    /// Seconds spent per screen (`script`, `clips`, ...), nil until the server has any.
    public var editSeconds: [String: Double]?
    /// How many minutes the same episode took before, as the user said; nil until asked.
    public var capcutMinutes: Int?

    /// Total seconds spent on this episode over all screens.
    public var totalEditSeconds: Double {
        guard let editSeconds else { return 0 }
        return editSeconds.values.reduce(0, +)
    }

    enum CodingKeys: String, CodingKey {
        case id, title, status, stage, error, generation
        case sourceMissing = "source_missing"
        case editSeconds = "edit_seconds"
        case capcutMinutes = "capcut_minutes"
        case scriptStatus = "script_status"
        case showId = "show_id"
        case fileName = "file_name"
        case sizeBytes = "size_bytes"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case setupStatus = "setup_status"
        case editStatus = "edit_status"
        case sourceKind = "source_kind"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        sizeBytes = try c.decodeIfPresent(Int.self, forKey: .sizeBytes)
        status = try c.decode(String.self, forKey: .status)
        stage = try c.decodeIfPresent(String.self, forKey: .stage)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
        setupStatus = try c.decodeIfPresent(String.self, forKey: .setupStatus)
        editStatus = try c.decodeIfPresent(String.self, forKey: .editStatus)
        sourceKind = try c.decodeIfPresent(String.self, forKey: .sourceKind)
        generation = try c.decodeIfPresent(Int.self, forKey: .generation)
        showId = try c.decodeIfPresent(String.self, forKey: .showId)
        scriptStatus = try c.decodeIfPresent(String.self, forKey: .scriptStatus)
        sourceMissing = try c.decodeIfPresent(Bool.self, forKey: .sourceMissing) ?? false
        editSeconds = try c.decodeIfPresent([String: Double].self, forKey: .editSeconds)
        capcutMinutes = try c.decodeIfPresent(Int.self, forKey: .capcutMinutes)
    }
}

public struct EpisodeDetail: Codable, Equatable, Sendable {
    public var episode: Episode
    public var clips: [Clip]
}

public struct HostSetup: Codable, Equatable, Sendable {
    public var box: [Double]?
    public var face: [Double]?
    public var seen: Double?

    public init(box: [Double]? = nil, face: [Double]? = nil, seen: Double? = nil) {
        self.box = box; self.face = face; self.seen = seen
    }
}

public struct Hosts: Codable, Equatable, Sendable {
    public var left: HostSetup?
    public var right: HostSetup?

    public init(left: HostSetup? = nil, right: HostSetup? = nil) { self.left = left; self.right = right }
}

public struct Setup: Codable, Equatable, Sendable {
    public var frame: [Double]?
    public var hosts: Hosts?
    public var voices: [String: String]?
    public var voiceConfidence: Double?

    public init(frame: [Double]? = nil, hosts: Hosts? = nil, voices: [String: String]? = nil, voiceConfidence: Double? = nil) {
        self.frame = frame; self.hosts = hosts; self.voices = voices; self.voiceConfidence = voiceConfidence
    }

    enum CodingKeys: String, CodingKey {
        case frame, hosts, voices
        case voiceConfidence = "voice_confidence"
    }
}

public struct Cut: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var kind: String?
    public var text: String?
    public var restored: Bool?
}

public struct HiddenCut: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String?
}

public struct EditFlag: Codable, Equatable, Sendable {
    public var at: Double
    public var why: String
}

public struct EditList: Codable, Equatable, Sendable {
    public var profile: String?
    public var sourceDuration: Double
    public var duration: Double
    public var keep: [[Double]]
    public var cuts: [Cut]
    public var hidden: [HiddenCut]?
    public var flags: [EditFlag]?

    enum CodingKeys: String, CodingKey {
        case profile, duration, keep, cuts, hidden, flags
        case sourceDuration = "source_duration"
    }
}

public struct Chapter: Codable, Equatable, Sendable {
    public var at: Double
    public var title: String

    public init(at: Double, title: String) {
        self.at = at
        self.title = title
    }
}

public struct EpisodeMeta: Codable, Equatable, Sendable {
    public var title: String?
    public var alternatives: [String]?
    public var summary: String?
    public var chapters: [Chapter]?

    public init(title: String? = nil, alternatives: [String]? = nil, summary: String? = nil, chapters: [Chapter]? = nil) {
        self.title = title; self.alternatives = alternatives; self.summary = summary; self.chapters = chapters
    }
}

public struct Loudness: Codable, Equatable, Sendable {
    public var integratedLufs: Double?
    public var truePeakDb: Double?

    enum CodingKeys: String, CodingKey {
        case integratedLufs = "integrated_lufs"
        case truePeakDb = "true_peak_db"
    }
}

public struct BundleEpisode: Codable, Equatable, Sendable {
    public var id: String
    public var title: String?
    public var source: String?
    public var duration: Double?
}

/// GET /api/episodes/:id/bundle (version 1).
public struct EditBundle: Codable, Equatable, Sendable {
    public var version: Int
    public var episode: BundleEpisode
    public var transcript: [Word]
    public var setup: Setup?
    public var clips: [Clip]
    public var edit: EditList?
    public var meta: EpisodeMeta?
    public var loudness: Loudness?
}

/// The `asset` sent with a new audio episode: the Photos asset and its display size.
public struct AssetInfo: Codable, Equatable, Sendable {
    public var localId: String
    public var duration: Double
    public var width: Double
    public var height: Double
    public var fps: Double

    public init(localId: String, duration: Double, width: Double, height: Double, fps: Double) {
        self.localId = localId; self.duration = duration; self.width = width; self.height = height; self.fps = fps
    }

    enum CodingKeys: String, CodingKey {
        case localId = "local_id"
        case duration, width, height, fps
    }
}

/// GET /api/episodes/:id/setup (the parts the phone needs).
public struct SetupState: Codable, Equatable, Sendable {
    public var status: String
    public var source: String?
    public var setup: Setup?
    public var swapSpeakers: Int?

    enum CodingKeys: String, CodingKey {
        case status, source, setup
        case swapSpeakers = "swap_speakers"
    }
}

/// Mouth-movement track uploaded with an audio episode (PUT /api/episodes/:id/mouth).
public struct MouthSample: Codable, Equatable, Sendable {
    public var t: Double
    public var left: Double
    public var right: Double

    public init(t: Double, left: Double, right: Double) { self.t = t; self.left = left; self.right = right }
}

public struct MouthTrack: Codable, Equatable, Sendable {
    public var rate: Int
    public var samples: [MouthSample]

    public init(rate: Int, samples: [MouthSample]) { self.rate = rate; self.samples = samples }
}

/// The two hosts' display names. Comes from the show (GET /api/settings today, the show record later);
/// never hard-coded in the app.
public struct HostNames: Codable, Equatable, Sendable {
    public var left: String
    public var right: String

    public init(left: String, right: String) {
        self.left = left
        self.right = right
    }

    public static let placeholder = HostNames(left: "Host 1", right: "Host 2")

    /// Names by screen side, after a swap of who sits where.
    public func onScreen(swapped: Bool) -> (left: String, right: String) {
        swapped ? (right, left) : (left, right)
    }
}

/// GET /api/settings: a back-compat view of the default show's host names.
public struct ShowSettings: Codable, Equatable, Sendable {
    public var hosts: HostNames
}

/// Setup statuses that ask the user to check the framing (`needs_tiff` is the pre-shows name).
public enum SetupStatus {
    public static func needsCheck(_ status: String?) -> Bool {
        status == "proposed" || status == "needs_review" || status == "needs_tiff"
    }
}

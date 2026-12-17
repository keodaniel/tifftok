import Foundation

// The script the AI proposes for an episode: GET /api/episodes/:id/script.
// Decoding is lenient: missing or odd fields fall back to defaults, unknown keys are ignored.

public struct ScriptTangent: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var topic: String
    public var reason: String
    /// "cut" or "keep".
    public var decision: String
    /// Why it is off-topic (task 26): logistics, restart, side_chat, inside_joke, private, plug, heated,
    /// or pre_show / post_show for the opening and closing trims. Nil on older scripts.
    public var flag: String?
    /// The producer's call: the review lists these first, as a question.
    public var ask: Bool
    /// "start" or "end" for the trims before the show starts and after it ends; nil for a middle stretch.
    public var edge: String?
    /// The AI wasn't sure it is off-topic (these default to keep).
    public var unsure: Bool

    public var isCut: Bool { decision == "cut" }

    /// What the row calls it: the trims get a plain name, a middle stretch its topic.
    public var label: String {
        switch edge {
        case "start": return topic.isEmpty ? "Before the show starts" : "Before the show starts: \(topic)"
        case "end": return topic.isEmpty ? "After the show ends" : "After the show ends: \(topic)"
        default: return topic
        }
    }

    /// The kind of off-topic talk in a few words, for the "Your call" question.
    public var flagText: String? {
        switch flag {
        case "logistics": return "Production talk"
        case "restart": return "A restart"
        case "side_chat": return "Side chat"
        case "inside_joke": return "An inside joke"
        case "private": return "Something private"
        case "plug": return "A plug"
        case "heated": return "A heated moment"
        default: return nil
        }
    }

    enum CodingKeys: String, CodingKey { case id, start, end, topic, reason, decision, flag, ask, edge, unsure }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        start = (try? c.decode(Double.self, forKey: .start)) ?? 0
        end = (try? c.decode(Double.self, forKey: .end)) ?? 0
        topic = (try? c.decode(String.self, forKey: .topic)) ?? ""
        reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
        decision = (try? c.decode(String.self, forKey: .decision)) ?? "cut"
        flag = try? c.decode(String.self, forKey: .flag)
        ask = (try? c.decode(Bool.self, forKey: .ask)) ?? false
        edge = try? c.decode(String.self, forKey: .edge)
        unsure = (try? c.decode(Bool.self, forKey: .unsure)) ?? false
    }
}

public struct ScriptReel: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var title: String
    public var hook: String
    public var caption: String?
    public var category: String?
    public var reason: String?
    public var score: Double?
    /// "make" or "skip".
    public var decision: String

    public var isMake: Bool { decision == "make" }
    public var duration: Double { max(0, end - start) }

    enum CodingKeys: String, CodingKey { case id, start, end, title, hook, caption, category, reason, score, decision }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        start = (try? c.decode(Double.self, forKey: .start)) ?? 0
        end = (try? c.decode(Double.self, forKey: .end)) ?? 0
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        hook = (try? c.decode(String.self, forKey: .hook)) ?? ""
        caption = try? c.decode(String.self, forKey: .caption)
        category = try? c.decode(String.self, forKey: .category)
        reason = try? c.decode(String.self, forKey: .reason)
        score = try? c.decode(Double.self, forKey: .score)
        decision = (try? c.decode(String.self, forKey: .decision)) ?? "make"
    }
}

public struct ScriptDoc: Codable, Equatable, Sendable {
    public var title: String
    public var alternatives: [String]
    public var summary: String?
    public var chapters: [Chapter]
    public var tangents: [ScriptTangent]
    public var reels: [ScriptReel]
    public var status: String?
    public var warning: String?

    enum CodingKeys: String, CodingKey { case title, alternatives, summary, chapters, tangents, reels, status, warning }

    /// True when the AI step failed and left the placeholder script: a warning, no Reels and nothing to cut.
    /// Approving it would make no Reels and cut nothing, so the review asks before going on.
    public var aiStepFailed: Bool {
        !(warning ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && reels.isEmpty && tangents.isEmpty
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        alternatives = (try? c.decode([String].self, forKey: .alternatives)) ?? []
        summary = try? c.decode(String.self, forKey: .summary)
        chapters = (try? c.decode([Chapter].self, forKey: .chapters)) ?? []
        tangents = (try? c.decode([ScriptTangent].self, forKey: .tangents)) ?? []
        reels = (try? c.decode([ScriptReel].self, forKey: .reels)) ?? []
        status = try? c.decode(String.self, forKey: .status)
        warning = try? c.decode(String.self, forKey: .warning)
    }

    /// A copy with one tangent or reel decision changed (used for instant UI updates).
    public func setting(_ itemId: String, to decision: String) -> ScriptDoc {
        var copy = self
        if let i = copy.tangents.firstIndex(where: { $0.id == itemId }) { copy.tangents[i].decision = decision }
        if let i = copy.reels.firstIndex(where: { $0.id == itemId }) { copy.reels[i].decision = decision }
        return copy
    }

    /// Current decision of a tangent or reel.
    public func decision(of itemId: String) -> String? {
        tangents.first(where: { $0.id == itemId })?.decision ?? reels.first(where: { $0.id == itemId })?.decision
    }
}

/// GET /api/episodes/:id/script: `status` is none | writing | proposed | approved.
public struct ScriptInfo: Codable, Equatable, Sendable {
    public var status: String
    public var script: ScriptDoc?

    enum CodingKeys: String, CodingKey { case status, script }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = (try? c.decode(String.self, forKey: .status)) ?? "none"
        script = try? c.decode(ScriptDoc.self, forKey: .script)
    }
}

/// Transcript text grouped into paragraphs per speaker turn, with the tangent each paragraph belongs to.
public struct ScriptParagraph: Equatable, Identifiable, Sendable {
    public var id: Int
    public var start: Double
    public var end: Double
    public var speaker: String?
    public var text: String
}

public enum ScriptText {
    /// Splits words into paragraphs on a speaker change, a gap over 1.5 s, or a sentence end after 70 words.
    public static func paragraphs(from words: [Word]) -> [ScriptParagraph] {
        var out: [ScriptParagraph] = []
        var parts: [String] = []
        var start = 0.0
        var end = 0.0
        var speaker: String?
        func flush() {
            if !parts.isEmpty {
                out.append(ScriptParagraph(id: out.count, start: start, end: end, speaker: speaker, text: parts.joined(separator: " ")))
            }
            parts = []
        }
        for w in words {
            let t = w.text.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if !parts.isEmpty {
                let turn = w.speaker != nil && speaker != nil && w.speaker != speaker
                let gap = w.start - end > 1.5
                let endsSentence = parts.last.map { $0.hasSuffix(".") || $0.hasSuffix("?") || $0.hasSuffix("!") } ?? false
                let long = parts.count >= 70 && endsSentence
                if turn || gap || long { flush() }
            }
            if parts.isEmpty { start = w.start; speaker = w.speaker }
            parts.append(t)
            end = w.end
            if speaker == nil { speaker = w.speaker }
        }
        flush()
        return out
    }

    /// The tangent a paragraph mostly falls inside (by its midpoint), if any.
    public static func tangent(for p: ScriptParagraph, in tangents: [ScriptTangent]) -> ScriptTangent? {
        let mid = (p.start + p.end) / 2
        return tangents.first { $0.start <= mid && mid < $0.end }
    }
}

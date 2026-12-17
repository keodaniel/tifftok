import Foundation

/// GET /api/episodes/:id/edit: the full-episode edit as the server holds it (restores and edited meta).
public struct EditState: Decodable, Equatable, Sendable {
    public var status: String?
    public var meta: EpisodeMeta?
    /// The whole stored meta object, so a save keeps keys the app doesn't edit (such as tags).
    public var rawMeta: [String: JSONValue]?
    public var cuts: [Cut]?
    public var restored: [String]
    /// Cuts the user made by selecting words (task 24); empty on older servers.
    public var added: [ManualCut]

    enum CodingKeys: String, CodingKey { case status, meta, cuts, restored, added }

    public init(status: String? = nil, meta: EpisodeMeta? = nil, rawMeta: [String: JSONValue]? = nil,
                cuts: [Cut]? = nil, restored: [String] = [], added: [ManualCut] = []) {
        self.status = status; self.meta = meta; self.rawMeta = rawMeta; self.cuts = cuts; self.restored = restored
        self.added = added
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        meta = try? c.decodeIfPresent(EpisodeMeta.self, forKey: .meta)
        rawMeta = try? c.decodeIfPresent([String: JSONValue].self, forKey: .meta)
        cuts = try? c.decodeIfPresent([Cut].self, forKey: .cuts)
        restored = (try? c.decodeIfPresent([String].self, forKey: .restored)) ?? []
        added = (try? c.decodeIfPresent([ManualCut].self, forKey: .added)) ?? []
    }
}

public extension JSONValue {
    /// The meta object to PATCH: `base` (the stored object) with the edited fields laid over it.
    static func metaObject(_ meta: EpisodeMeta, base: [String: JSONValue]? = nil) -> JSONValue {
        var o: [String: JSONValue] = base ?? [:]
        if let t = meta.title { o["title"] = .string(t) }
        if let a = meta.alternatives { o["alternatives"] = .array(a.map { JSONValue.string($0) }) }
        if let s = meta.summary { o["summary"] = .string(s) }
        if let chapters = meta.chapters {
            let rows: [JSONValue] = chapters.map { ch in
                JSONValue.object(["at": .number(ch.at), "title": .string(ch.title)])
            }
            o["chapters"] = .array(rows)
        }
        return .object(o)
    }
}


import Foundation

// Shows (task 13 API, task 16): GET /api/shows -> {shows, default_id}. Unknown keys (ai, clips, ...) are ignored.

public struct ShowHost: Codable, Equatable, Sendable {
    public var name: String
    public var seat: String?

    public init(name: String, seat: String? = nil) { self.name = name; self.seat = seat }
}

public struct ShowBrand: Codable, Equatable, Sendable {
    public var captionFont: String?
    public var captionColor: String?
    public var captionHighlight: String?
    public var captionUppercase: Bool?
    public var hookTitle: Bool?
    public var hookFont: String?
    public var hookColor: String?
    public var hookBox: String?
    public var endText: String?

    public init(captionFont: String? = nil, captionColor: String? = nil, captionHighlight: String? = nil,
                captionUppercase: Bool? = nil, hookTitle: Bool? = nil, hookFont: String? = nil,
                hookColor: String? = nil, hookBox: String? = nil, endText: String? = nil) {
        self.captionFont = captionFont; self.captionColor = captionColor; self.captionHighlight = captionHighlight
        self.captionUppercase = captionUppercase; self.hookTitle = hookTitle; self.hookFont = hookFont
        self.hookColor = hookColor; self.hookBox = hookBox; self.endText = endText
    }

    enum CodingKeys: String, CodingKey {
        case captionFont = "caption_font"
        case captionColor = "caption_color"
        case captionHighlight = "caption_highlight"
        case captionUppercase = "caption_uppercase"
        case hookTitle = "hook_title"
        case hookFont = "hook_font"
        case hookColor = "hook_color"
        case hookBox = "hook_box"
        case endText = "end_text"
    }
}

public struct Show: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var hosts: [ShowHost]
    public var brand: ShowBrand?
    /// Integrated loudness (LUFS) the show wants for podcast audio. The server doesn't send one yet.
    public var loudnessTarget: Double?

    public init(id: String, name: String, hosts: [ShowHost] = [], brand: ShowBrand? = nil, loudnessTarget: Double? = nil) {
        self.id = id; self.name = name; self.hosts = hosts; self.brand = brand; self.loudnessTarget = loudnessTarget
    }

    enum CodingKeys: String, CodingKey {
        case id, name, hosts, brand
        case loudnessTarget = "loudness_target"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        hosts = try c.decodeIfPresent([ShowHost].self, forKey: .hosts) ?? []
        brand = try? c.decodeIfPresent(ShowBrand.self, forKey: .brand)
        loudnessTarget = try? c.decodeIfPresent(Double.self, forKey: .loudnessTarget)
    }
}

public struct ShowList: Codable, Equatable, Sendable {
    public var shows: [Show]
    public var defaultId: String?

    public init(shows: [Show] = [], defaultId: String? = nil) { self.shows = shows; self.defaultId = defaultId }

    enum CodingKeys: String, CodingKey {
        case shows
        case defaultId = "default_id"
    }

    /// The show with `id`, else the default show, else the first.
    public func show(id: String?) -> Show? {
        if let id, let s = shows.first(where: { $0.id == id }) { return s }
        if let d = defaultId, let s = shows.first(where: { $0.id == d }) { return s }
        return shows.first
    }
}

extension Show {
    /// Host names by seat; a side with no host keeps the placeholder.
    public var hostNames: HostNames {
        let left: String? = hosts.first(where: { $0.seat == "left" })?.name
        let right: String? = hosts.first(where: { $0.seat == "right" })?.name
        return HostNames(left: left ?? HostNames.placeholder.left, right: right ?? HostNames.placeholder.right)
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIError: Error, Equatable, LocalizedError {
    case signedOut
    case server(status: Int, message: String)
    case badResponse
    /// The phone has no connection.
    case offline
    /// The server didn't answer in time.
    case timedOut
    /// There is a connection but the server can't be reached.
    case unreachable

    public var errorDescription: String? {
        switch self {
        case .signedOut: return "Please sign in again."
        case .server(_, let message): return message
        case .badResponse: return "Something unexpected came back. Try again in a moment."
        case .offline: return "You're offline. Check your connection and try again."
        case .timedOut: return "The server didn't answer in time. Try again."
        case .unreachable: return "Can't reach the server right now. Try again in a moment."
        }
    }

    /// The friendly case for a transport error, or nil when the URL error is something else.
    public static func from(urlError error: URLError) -> APIError? {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        case .timedOut:
            return .timedOut
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return .unreachable
        default:
            return nil
        }
    }
}

/// Text that is safe to show to a person for any error: never an error domain or a raw code.
public func friendlyMessage(for error: Error) -> String {
    if let api = error as? APIError { return api.errorDescription ?? "Something went wrong. Try again." }
    if let url = error as? URLError {
        if let api = APIError.from(urlError: url) { return api.errorDescription ?? "Something went wrong. Try again." }
        return "Can't reach the server right now. Try again in a moment."
    }
    if error is CancellationError { return "Stopped. Try again when you're ready." }
    if let known = error as? LocalizedError, let text = known.errorDescription, !text.isEmpty,
       !text.contains("Domain"), !text.contains("error -") {
        return text
    }
    return "Something went wrong. Try again."
}

public struct CreatedEpisode: Equatable, Sendable {
    public var id: String
    public var partSize: Int
    public var partCount: Int
}

public final class APIClient: @unchecked Sendable {
    public typealias AuthProvider = @Sendable () async -> [String: String]

    public let baseURL: URL
    private let auth: AuthProvider
    private let session: URLSession
    private let decoder = JSONDecoder()

    public init(baseURL: URL, session: URLSession = .shared, auth: @escaping AuthProvider) {
        self.baseURL = baseURL
        self.session = session
        self.auth = auth
    }

    // MARK: Endpoints

    public func listEpisodes() async throws -> [EpisodeSummary] {
        struct R: Decodable { let episodes: [EpisodeSummary] }
        let r: R = try await send("GET", "/api/episodes")
        return r.episodes
    }

    public func episode(_ id: String) async throws -> EpisodeDetail {
        try await send("GET", "/api/episodes/\(id)")
    }

    /// `source` is "audio" or "video". `asset` and `setup` are optional JSON objects.
    public func createEpisode(
        fileName: String, sizeBytes: Int, title: String? = nil,
        source: String = "video", asset: AssetInfo? = nil, setup: Setup? = nil
    ) async throws -> CreatedEpisode {
        struct Body: Encodable {
            let file_name: String
            let size_bytes: Int
            let title: String?
            let source: String
            let asset: AssetInfo?
            let setup: Setup?
        }
        struct R: Decodable { let id: String; let part_size: Int; let part_count: Int }
        let r: R = try await send("POST", "/api/episodes", body: Body(
            file_name: fileName, size_bytes: sizeBytes, title: title, source: source, asset: asset, setup: setup))
        return CreatedEpisode(id: r.id, partSize: r.part_size, partCount: r.part_count)
    }

    public func uploadPart(_ id: String, n: Int, data: Data) async throws {
        _ = try await raw("PUT", "/api/episodes/\(id)/parts/\(n)", body: data, contentType: "application/octet-stream")
    }

    public func uploadedParts(_ id: String) async throws -> [Int] {
        struct R: Decodable { let parts: [Int] }
        let r: R = try await send("GET", "/api/episodes/\(id)/parts")
        return r.parts
    }

    @discardableResult
    public func complete(_ id: String) async throws -> String {
        struct R: Decodable { let status: String }
        let r: R = try await send("POST", "/api/episodes/\(id)/complete")
        return r.status
    }

    public func putMouth(_ id: String, _ track: MouthTrack) async throws {
        let data = try JSONEncoder().encode(track)
        _ = try await raw("PUT", "/api/episodes/\(id)/mouth", body: data, contentType: "application/json")
    }

    public func setupState(_ id: String) async throws -> SetupState {
        try await send("GET", "/api/episodes/\(id)/setup")
    }

    /// action is "confirm" or "swap".
    public func setupAction(_ id: String, action: String) async throws {
        struct Body: Encodable { let action: String }
        _ = try await raw("POST", "/api/episodes/\(id)/setup", body: try JSONEncoder().encode(Body(action: action)), contentType: "application/json")
    }

    public func confirmSetup(_ id: String) async throws { try await setupAction(id, action: "confirm") }
    public func swapSpeakers(_ id: String) async throws { try await setupAction(id, action: "swap") }

    /// The hosts' names for the default show; placeholders when the server has none.
    public func hostNames() async throws -> HostNames {
        do {
            let s: ShowSettings = try await send("GET", "/api/settings")
            return s.hosts
        } catch APIError.server(let status, _) where status == 404 {
            return .placeholder
        }
    }

    public func bundle(_ id: String) async throws -> EditBundle {
        try await send("GET", "/api/episodes/\(id)/bundle")
    }

    /// Fields to change on a clip: start_s, end_s, layout, hook, caption, subtitle_overrides.
    public func patchClip(_ id: String, fields: [String: JSONValue]) async throws -> Clip {
        try await send("PATCH", "/api/clips/\(id)", body: fields)
    }

    /// Keep or skip a clip: "approved", "rejected", or nil to clear the decision.
    public func decide(clipId: String, decision: String?) async throws {
        struct Body: Encodable {
            let decision: String?
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: Keys.self)
                try c.encode(decision, forKey: .decision)  // nil encodes as JSON null
            }
            enum Keys: String, CodingKey { case decision }
        }
        _ = try await raw("POST", "/api/clips/\(clipId)/decision",
                          body: try JSONEncoder().encode(Body(decision: decision)), contentType: "application/json")
    }

    /// Marks a Reel as posted (`postedAt` is ISO 8601), or clears it when nil.
    public func markPosted(clipId: String, postedAt: String?) async throws {
        if let postedAt {
            _ = try await raw("POST", "/api/clips/\(clipId)/posted",
                              body: try JSONEncoder().encode(["posted_at": postedAt]), contentType: "application/json")
        } else {
            _ = try await raw("DELETE", "/api/clips/\(clipId)/posted", body: nil, contentType: nil)
        }
    }

    /// Fields to change on the full-episode edit: meta, restored.
    public func patchEdit(_ id: String, fields: [String: JSONValue]) async throws {
        _ = try await raw("PATCH", "/api/episodes/\(id)/edit", body: try JSONEncoder().encode(fields), contentType: "application/json")
    }

    /// The full-episode edit state (restored cuts, edited meta).
    public func edit(_ id: String) async throws -> EditState {
        try await send("GET", "/api/episodes/\(id)/edit")
    }

    /// Saves which cuts the user put back (ids of restored cuts).
    public func patchRestored(_ id: String, restored: [String]) async throws {
        let ids: [JSONValue] = restored.sorted().map { JSONValue.string($0) }
        try await patchEdit(id, fields: ["restored": .array(ids)])
    }

    /// Saves the full-episode decisions in one request: restored cut ids and the user's own cuts.
    public func patchDecisions(_ id: String, _ d: EditDecisions) async throws {
        let ids: [JSONValue] = d.restored.sorted().map { JSONValue.string($0) }
        let added: [JSONValue] = d.added.map { m in
            JSONValue.object(["id": .string(m.id), "start": .number(m.start), "end": .number(m.end)])
        }
        try await patchEdit(id, fields: ["restored": .array(ids), "added": .array(added)])
    }

    /// Makes a clip from a stretch of the transcript (task 24, "Make a Reel").
    public func createClip(_ episodeId: String, start: Double, end: Double, title: String) async throws -> Clip {
        struct Out: Decodable { let clip: Clip }
        let body: [String: JSONValue] = ["start_s": .number(start), "end_s": .number(end), "title": .string(title)]
        let out: Out = try await send("POST", "/api/episodes/\(episodeId)/clips", body: body)
        return out.clip
    }

    /// Adds a Reel to a proposed script (made when the script is approved).
    public func addScriptReel(_ episodeId: String, start: Double, end: Double, title: String) async throws -> ScriptInfo {
        let reel: JSONValue = .object(["start": .number(start), "end": .number(end), "title": .string(title)])
        return try await patchScript(episodeId, fields: ["add_reel": reel])
    }

    /// Saves the edited title, summary, chapters. `base` is the stored meta object so other keys survive.
    public func patchMeta(_ id: String, meta: EpisodeMeta, base: [String: JSONValue]? = nil) async throws {
        try await patchEdit(id, fields: ["meta": JSONValue.metaObject(meta, base: base)])
    }

    /// GET /api/shows; nil when the server doesn't have shows yet (404).
    public func shows() async throws -> ShowList? {
        do {
            let list: ShowList = try await send("GET", "/api/shows")
            return list
        } catch APIError.server(let status, _) where status == 404 {
            return nil
        }
    }

    // MARK: Review account, edit time

    /// GET /api/me: who the server thinks this is. An older server without the route means an editor.
    public func me() async throws -> Me {
        do {
            let me: Me = try await send("GET", "/api/me")
            return me
        } catch APIError.server(let status, _) where status == 404 {
            return Me(role: "editor", readOnly: false)
        }
    }

    /// Adds active seconds spent on one screen of an episode (0 < seconds <= 3600 per call).
    public func addEditTime(_ id: String, screen: EditScreen, seconds: Double) async throws {
        struct Body: Encodable { let screen: String; let seconds: Double }
        _ = try await raw("POST", "/api/episodes/\(id)/edit-time",
                          body: try JSONEncoder().encode(Body(screen: screen.rawValue, seconds: seconds)),
                          contentType: "application/json")
    }

    /// Saves how long the user says the episode would have taken before (1 to 1440 minutes).
    public func setCapcutMinutes(_ id: String, minutes: Int) async throws {
        struct Body: Encodable { let capcut_minutes: Int }
        _ = try await raw("PATCH", "/api/episodes/\(id)",
                          body: try JSONEncoder().encode(Body(capcut_minutes: minutes)),
                          contentType: "application/json")
    }

    // MARK: Script review, episode menu, push

    /// GET /api/episodes/:id/script.
    public func script(_ id: String) async throws -> ScriptInfo {
        try await send("GET", "/api/episodes/\(id)/script")
    }

    /// Fields: `decisions` ({id: "cut"|"keep"|"make"|"skip"}), `title`, `chapters`.
    public func patchScript(_ id: String, fields: [String: JSONValue]) async throws -> ScriptInfo {
        try await send("PATCH", "/api/episodes/\(id)/script", body: fields)
    }

    public func reviseScript(_ id: String, feedback: String) async throws {
        _ = try await raw("POST", "/api/episodes/\(id)/script/revise",
                          body: try JSONEncoder().encode(["feedback": feedback]), contentType: "application/json")
    }

    /// `full` also makes the full episode after approval (nil leaves the server's choice).
    public func approveScript(_ id: String, full: Bool? = nil) async throws {
        var fields: [String: JSONValue] = [:]
        if let full { fields["full"] = .bool(full) }
        _ = try await raw("POST", "/api/episodes/\(id)/script/approve",
                          body: try JSONEncoder().encode(fields), contentType: "application/json")
    }

    public func renameEpisode(_ id: String, title: String) async throws {
        _ = try await raw("PATCH", "/api/episodes/\(id)",
                          body: try JSONEncoder().encode(["title": title]), contentType: "application/json")
    }

    public func deleteEpisode(_ id: String) async throws {
        _ = try await raw("DELETE", "/api/episodes/\(id)", body: nil, contentType: nil)
    }

    /// mode: "clips" (pick new clips), "full" (start over) or "render" (video episodes only).
    public func reprocess(_ id: String, mode: String) async throws {
        _ = try await raw("POST", "/api/episodes/\(id)/reprocess",
                          body: try JSONEncoder().encode(["mode": mode]), contentType: "application/json")
    }

    /// The transcript words; nil when the server has none yet (404).
    public func transcript(_ id: String) async throws -> [Word]? {
        struct R: Decodable { let words: [Word] }
        do {
            let r: R = try await send("GET", "/api/episodes/\(id)/transcript")
            return r.words
        } catch APIError.server(let status, _) where status == 404 {
            return nil
        }
    }

    /// Registers this phone's APNs device token (hex string).
    public func registerPush(token: String) async throws {
        _ = try await raw("POST", "/api/push/apns",
                          body: try JSONEncoder().encode(["token": token]), contentType: "application/json")
    }

    public func unregisterPush(token: String) async throws {
        let safe = token.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? token
        _ = try await raw("DELETE", "/api/push/apns/\(safe)", body: nil, contentType: nil)
    }

    // MARK: Transport

    private func send<T: Decodable>(_ method: String, _ path: String) async throws -> T {
        let data = try await raw(method, path, body: nil, contentType: nil)
        return try decode(data)
    }

    private func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B) async throws -> T {
        let data = try await raw(method, path, body: try JSONEncoder().encode(body), contentType: "application/json")
        return try decode(data)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try decoder.decode(T.self, from: data) } catch { throw APIError.badResponse }
    }

    private func raw(_ method: String, _ path: String, body: Data?, contentType: String?) async throws -> Data {
        guard let url = URL(string: path, relativeTo: baseURL) else { throw APIError.badResponse }
        var req = URLRequest(url: url)
        req.httpMethod = method
        for (k, v) in await auth() { req.setValue(v, forHTTPHeaderField: k) }
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        req.httpBody = body
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch let urlError as URLError {
            if let mapped = APIError.from(urlError: urlError) { throw mapped }
            if urlError.code == .cancelled { throw CancellationError() }
            throw APIError.unreachable
        }
        guard let http = resp as? HTTPURLResponse else { throw APIError.badResponse }
        if http.statusCode == 401 { throw APIError.signedOut }
        if http.statusCode == 403 {
            // The review account's refused writes answer 403 with a JSON message; Access's own 403 is HTML.
            struct E: Decodable { let error: String }
            if let e = try? decoder.decode(E.self, from: data) {
                throw APIError.server(status: 403, message: e.error)
            }
            throw APIError.signedOut
        }
        // Cloudflare Access answers an expired session with a redirect to an HTML login page.
        if let type = http.value(forHTTPHeaderField: "Content-Type"), type.contains("text/html"), http.statusCode < 300 {
            throw APIError.signedOut
        }
        guard (200..<300).contains(http.statusCode) else {
            struct E: Decodable { let error: String }
            let message = (try? decoder.decode(E.self, from: data))?.error ?? "Something went wrong on our side. Try again in a moment."
            throw APIError.server(status: http.statusCode, message: message)
        }
        return data
    }
}

/// Minimal JSON value for PATCH bodies.
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}

import Foundation

/// An in-memory stand-in for the Worker API (task 18). Registered on the URLSession that
/// `AuthStore.makeClient()` builds in demo mode; answers every route the app calls and keeps state,
/// so renames, decisions, edits, script approval and uploads all stick until the app quits.
final class DemoServer: URLProtocol {
    private let stateLock = NSLock()
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path.hasPrefix("/api/") ?? false
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let fault = DemoMode.fault
        if fault == .offline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        let body = Self.readBody(request)
        // The review account: the env says so, or the request carries a review code's Access headers.
        let reviewer: Bool = DemoMode.isReviewer || request.value(forHTTPHeaderField: "CF-Access-Client-Id") != nil
        let delay: TimeInterval = fault == .slow ? 3 : 0
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.isStopped() else { return }
            let reply: DemoReply
            if fault == .server500 {
                reply = DemoReply.failure(500, "Server is having a moment")
            } else {
                reply = DemoStore.shared.handle(method: method, path: path, body: body, reviewer: reviewer)
            }
            self.deliver(reply)
        }
    }

    override func stopLoading() {
        stateLock.lock()
        stopped = true
        stateLock.unlock()
    }

    private func isStopped() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    private func deliver(_ reply: DemoReply) {
        guard let url = request.url,
              let http = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Type": "application/json"])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    /// URLSession hands the body over as a stream.
    private static func readBody(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            out.append(buffer, count: n)
        }
        return out
    }
}

struct DemoReply {
    var status: Int
    var data: Data

    static func ok(_ object: Any, status: Int = 200) -> DemoReply {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data("{}".utf8)
        return DemoReply(status: status, data: data)
    }

    static func failure(_ status: Int, _ message: String) -> DemoReply {
        ok(["error": message], status: status)
    }
}

typealias DemoJSON = [String: Any]

/// One episode held by the demo server.
final class DemoEpisode {
    var fields: DemoJSON
    var clips: [DemoJSON] = []
    var bundle: DemoJSON?
    var setup: DemoJSON?
    var swapSpeakers = 0
    var script: DemoJSON?
    var scriptWritingSince: Date?
    var hasTranscript = false
    var editMeta: DemoJSON?
    var editCuts: [Any] = []
    var restored: [Any] = []
    var added: [Any] = []
    var parts = Set<Int>()
    var mouthSent = false

    init(fields: DemoJSON) { self.fields = fields }

    var id: String { fields["id"] as? String ?? "" }
}

/// Seed data and the route table.
final class DemoStore: @unchecked Sendable {
    static let shared = DemoStore()

    private let lock = NSLock()
    private var episodes: [DemoEpisode] = []
    private var created = 0
    /// True while answering a request from the read-only review account.
    private var reviewerCall = false

    static let doneId = "demo-done"
    static let reviewId = "demo-review"
    static let processingId = "demo-processing"
    static let failedId = "demo-failed"
    static let videoId = "demo-video"
    /// Audio episodes whose original video "is on this phone" (the synthetic video).
    static let audioWithVideo: Set<String> = [doneId, reviewId]

    private init() {
        episodes = Self.seed()
    }

    // MARK: Fixtures

    private static func readFixture(_ name: String) -> DemoJSON {
        let bundle = Bundle(for: DemoStore.self)
        guard let url = bundle.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? DemoJSON
        else { return [:] }
        return object
    }

    /// The fixture bundle as JSON data (what `GET /bundle` returns for the done episode).
    static func bundleData() -> Data {
        let json = makeBundle()
        return (try? JSONSerialization.data(withJSONObject: json, options: [])) ?? Data()
    }

    /// Two minutes of words; the speaker changes every 7 s like the synthetic video.
    static func makeTranscript() -> [Any] {
        let vocab: [String] = [
            "So", "we", "started", "this", "show", "because", "nobody", "asked", "us", "to",
            "and", "honestly", "it", "turned", "into", "the", "best", "decision", "we", "made",
            "planning", "is", "overrated", "you", "know", "what", "I", "mean", "right", "well",
        ]
        var out: [Any] = []
        var t: Double = 0
        var i = 0
        while t < 118 {
            let turn: Int = Int(t / 7)
            let speaker: String = turn % 2 == 0 ? "SPEAKER_00" : "SPEAKER_01"
            var text: String = vocab[i % vocab.count]
            if i % 9 == 8 { text += "." }
            let length: Double = 0.25 + Double(i % 3) * 0.08
            let start: Double = (t * 100).rounded() / 100
            let end: Double = ((t + length) * 100).rounded() / 100
            out.append([start, end, text, speaker] as [Any])
            t += length + 0.06
            i += 1
        }
        return out
    }

    private static func clipSpecs() -> [DemoJSON] {
        [
            ["start": 62.0, "end": 92.0, "title": "The turning point", "hook": "Then it clicked",
             "category": "insight", "score": 81.0, "layout": "split", "caption": "The moment it all changed.",
             "reason": "Clear turn in the story"],
            ["start": 95.0, "end": 118.0, "title": "What we would tell you", "hook": "One honest tip",
             "category": "advice", "score": 74.0, "layout": "wide", "caption": "Our one tip.",
             "reason": "Ends on a strong line"],
        ]
    }

    /// The fixture bundle with a full transcript, the synthetic video's host boxes and three clips.
    private static func makeBundle() -> DemoJSON {
        var json = readFixture("bundle")
        json["episode"] = ["id": doneId, "title": "Why we stopped planning", "source": "audio", "duration": 120.0] as DemoJSON
        json["transcript"] = makeTranscript()
        json["setup"] = makeSetup()
        var clips: [Any] = []
        if let fixtureClips = json["clips"] as? [Any] { clips = fixtureClips }
        var n = 2
        for spec in clipSpecs() {
            var clip = spec
            clip["id"] = String(format: "clip%02d", n)
            n += 1
            clips.append(clip)
        }
        json["clips"] = clips
        return json
    }

    private static func makeSetup() -> DemoJSON {
        let left: DemoJSON = ["box": SyntheticVideo.leftBox, "face": SyntheticVideo.leftFace, "seen": 0.9]
        let right: DemoJSON = ["box": SyntheticVideo.rightBox, "face": SyntheticVideo.rightFace, "seen": 0.9]
        return [
            "frame": [Double(SyntheticVideo.width), Double(SyntheticVideo.height)],
            "hosts": ["left": left, "right": right] as DemoJSON,
            "voices": ["SPEAKER_00": "left", "SPEAKER_01": "right"],
            "voice_confidence": 0.73,
        ]
    }

    private static func episodeFields(
        id: String, title: String, status: String, stage: Any = NSNull(), error: Any = NSNull(),
        created: String, source: String, setupStatus: String, scriptStatus: Any = NSNull(),
        editStatus: String = "none"
    ) -> DemoJSON {
        [
            "id": id, "title": title, "status": status, "stage": stage, "error": error,
            "created_at": created, "updated_at": created,
            "setup_status": setupStatus, "edit_status": editStatus, "script_status": scriptStatus,
            "source_kind": source, "show_id": "demo-show", "file_name": "\(id).m4a",
            "size_bytes": 1_000_000, "generation": 0,
            "edit_seconds": NSNull(), "capcut_minutes": NSNull(),
        ]
    }

    private static func serverClips(episodeId: String, from clips: [Any], decisions: Bool) -> [DemoJSON] {
        var out: [DemoJSON] = []
        for (i, raw) in clips.enumerated() {
            guard let c = raw as? DemoJSON else { continue }
            let key: String = c["id"] as? String ?? "clip\(i + 1)"
            let item: DemoJSON = [
                "id": "\(episodeId)-c\(i + 1)", "key": key,
                "start_s": c["start"] ?? 0, "end_s": c["end"] ?? 0,
                "title": c["title"] ?? "", "hook": c["hook"] ?? "", "caption": c["caption"] ?? "",
                "category": c["category"] ?? "story", "score": c["score"] ?? 70,
                "layout": c["layout"] ?? "active_speaker", "reason": c["reason"] ?? "",
                "decision": NSNull(), "subtitle_overrides": [String: String](),
                "render_status": "done", "version": 1, "has_poster": false,
            ]
            out.append(item)
        }
        return out
    }

    private static func seed() -> [DemoEpisode] {
        let bundle = makeBundle()
        let bundleClips: [Any] = bundle["clips"] as? [Any] ?? []
        let scriptFixture = readFixture("script")

        let done = DemoEpisode(fields: episodeFields(
            id: doneId, title: "Why we stopped planning", status: "ready",
            created: "2026-12-12T18:00:00Z", source: "audio", setupStatus: "confirmed", editStatus: "ready"))
        done.bundle = bundle
        // 34 minutes of editing so far, so the episode screen shows its time line.
        done.fields["edit_seconds"] = ["script": 600.0, "clips": 900.0, "full_episode": 540.0] as [String: Double]
        done.setup = makeSetup()
        done.hasTranscript = true
        done.clips = serverClips(episodeId: doneId, from: bundleClips, decisions: false)
        done.editMeta = bundle["meta"] as? DemoJSON
        done.editCuts = (bundle["edit"] as? DemoJSON)?["cuts"] as? [Any] ?? []

        let review = DemoEpisode(fields: episodeFields(
            id: reviewId, title: "Pilot: raw recording", status: "waiting_review",
            created: "2026-12-11T16:30:00Z", source: "audio", setupStatus: "proposed", scriptStatus: "proposed"))
        review.setup = makeSetup()
        review.script = scriptFixture
        review.hasTranscript = true

        let processing = DemoEpisode(fields: episodeFields(
            id: processingId, title: "Episode Dec 10", status: "processing", stage: "transcribing",
            created: "2026-12-10T12:00:00Z", source: "audio", setupStatus: "confirmed"))

        let failed = DemoEpisode(fields: episodeFields(
            id: failedId, title: "Episode Dec 9", status: "failed",
            error: "The recording had no speech to work with.",
            created: "2026-12-09T09:00:00Z", source: "audio", setupStatus: "confirmed"))

        let video = DemoEpisode(fields: episodeFields(
            id: videoId, title: "Studio session (video)", status: "ready",
            created: "2026-12-08T20:00:00Z", source: "video", setupStatus: "confirmed"))
        video.clips = serverClips(episodeId: videoId, from: bundleClips, decisions: false)
        video.setup = makeSetup()

        return [done, review, processing, failed, video]
    }

    // MARK: Routes

    func handle(method: String, path: String, body: Data, reviewer: Bool = false) -> DemoReply {
        lock.lock()
        defer { lock.unlock() }
        reviewerCall = reviewer
        if reviewer && method != "GET" {
            return DemoReply.failure(403, "This demo account can't change anything.")
        }
        let json = (try? JSONSerialization.jsonObject(with: body, options: [])) as? DemoJSON ?? [:]
        let parts: [String] = path.split(separator: "/").map(String.init)
        // parts[0] == "api"
        guard parts.count >= 2, parts[0] == "api" else { return DemoReply.failure(404, "Not found") }
        let area = parts[1]

        switch (method, area) {
        case ("GET", "me"):
            return DemoReply.ok(["role": reviewer ? "reviewer" : "editor", "read_only": reviewer])
        case ("GET", "shows"):
            return showsReply()
        case ("GET", "settings"):
            return DemoReply.ok(["hosts": ["left": "Alex", "right": "Sam"]])
        case ("GET", "episodes") where parts.count == 2:
            let visible: [DemoEpisode] = reviewer ? episodes.filter { $0.id == Self.doneId } : episodes
            return DemoReply.ok(["episodes": visible.map { summary($0) }])
        case ("POST", "episodes") where parts.count == 2:
            return createEpisode(json)
        case (_, "episodes") where parts.count >= 3:
            return episodeRoute(method, parts, json, body)
        case ("PATCH", "clips") where parts.count == 3:
            return patchClip(parts[2], json)
        case ("POST", "clips") where parts.count == 4 && parts[3] == "decision":
            return decide(parts[2], json)
        case ("POST", "clips") where parts.count == 4 && parts[3] == "posted":
            return markPosted(parts[2], json["posted_at"] ?? ISO8601DateFormatter().string(from: Date()))
        case ("DELETE", "clips") where parts.count == 4 && parts[3] == "posted":
            return markPosted(parts[2], NSNull())
        case ("POST", "push") where parts.count >= 3:
            return DemoReply.ok(["ok": true])
        case ("DELETE", "push"):
            return DemoReply.ok(["ok": true])
        default:
            return DemoReply.failure(404, "Not found")
        }
    }

    private func find(_ id: String) -> DemoEpisode? {
        episodes.first { $0.id == id }
    }

    private func showsReply() -> DemoReply {
        let show: DemoJSON = [
            "id": "demo-show", "name": "The Demo Show",
            "hosts": [["name": "Alex", "seat": "left"], ["name": "Sam", "seat": "right"]],
        ]
        return DemoReply.ok(["shows": [show], "default_id": "demo-show"])
    }

    private func summary(_ ep: DemoEpisode) -> DemoJSON {
        var out = ep.fields
        out["clip_count"] = ep.clips.count
        out.removeValue(forKey: "file_name")
        out.removeValue(forKey: "size_bytes")
        return out
    }

    private func createEpisode(_ json: DemoJSON) -> DemoReply {
        created += 1
        let id = "demo-new-\(created)"
        let size: Int = json["size_bytes"] as? Int ?? 1_000_000
        let partSize = 50 * 1024 * 1024
        let count: Int = max(1, (size + partSize - 1) / partSize)
        let title: String = (json["title"] as? String) ?? "New episode"
        let source: String = (json["source"] as? String) ?? "video"
        let ep = DemoEpisode(fields: Self.episodeFields(
            id: id, title: title, status: "uploading", created: Self.nowString(), source: source,
            setupStatus: json["setup"] == nil ? "none" : "proposed"))
        ep.fields["file_name"] = json["file_name"] ?? "episode.m4a"
        ep.fields["size_bytes"] = size
        if let setup = json["setup"] as? DemoJSON { ep.setup = setup }
        episodes.insert(ep, at: 0)
        return DemoReply.ok(["id": id, "part_size": partSize, "part_count": count], status: 201)
    }

    private static func nowString() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    /// An upload the phone resumes after a relaunch: the demo server forgot it, so it adopts it.
    private func adopt(_ id: String) -> DemoEpisode {
        if let ep = find(id) { return ep }
        let ep = DemoEpisode(fields: Self.episodeFields(
            id: id, title: "Resumed upload", status: "uploading", created: Self.nowString(),
            source: "audio", setupStatus: "none"))
        episodes.insert(ep, at: 0)
        return ep
    }

    private func episodeRoute(_ method: String, _ parts: [String], _ json: DemoJSON, _ body: Data) -> DemoReply {
        let id = parts[2]
        let rest: [String] = Array(parts.dropFirst(3))

        // Upload routes tolerate an unknown id (a resumed upload).
        if rest.first == "parts" || rest.first == "complete" || rest.first == "mouth" {
            let ep = adopt(id)
            switch (method, rest.count) {
            case ("PUT", 2):
                if DemoMode.fault == .uploadfail { return DemoReply.failure(500, "Server is having a moment") }
                if let n = Int(rest[1]) { ep.parts.insert(n) }
                return DemoReply.ok(["ok": true])
            case ("GET", 1):
                return DemoReply.ok(["parts": ep.parts.sorted()])
            case ("POST", _) where rest.first == "complete":
                ep.fields["status"] = "processing"
                ep.fields["stage"] = "transcribing"
                return DemoReply.ok(["status": "queued"])
            case ("PUT", 1) where rest.first == "mouth":
                ep.mouthSent = true
                return DemoReply.ok(["ok": true])
            default:
                return DemoReply.failure(404, "Not found")
            }
        }

        guard let ep = find(id), !reviewerCall || id == Self.doneId else {
            return DemoReply.failure(404, "Episode not found")
        }

        if rest.isEmpty {
            switch method {
            case "GET":
                return DemoReply.ok(["episode": ep.fields, "clips": ep.clips])
            case "PATCH":
                if let minutes = json["capcut_minutes"] as? Int {
                    guard minutes >= 1 && minutes <= 1440 else {
                        return DemoReply.failure(400, "capcut_minutes must be 1 to 1440")
                    }
                    ep.fields["capcut_minutes"] = minutes
                    return DemoReply.ok(["episode": ep.fields])
                }
                if let title = json["title"] as? String, !title.trimmingCharacters(in: .whitespaces).isEmpty {
                    ep.fields["title"] = title.trimmingCharacters(in: .whitespaces)
                    return DemoReply.ok(["episode": ep.fields])
                }
                return DemoReply.failure(400, "Title must be 1 to 120 characters")
            case "DELETE":
                episodes.removeAll { $0.id == id }
                return DemoReply.ok(["ok": true])
            default:
                return DemoReply.failure(404, "Not found")
            }
        }

        switch (method, rest[0]) {
        case ("POST", "edit-time"):
            return addEditTime(ep, json)
        case ("GET", "bundle"):
            if let bundle = ep.bundle { return DemoReply.ok(bundle) }
            return DemoReply.failure(404, "The edit isn't ready yet")
        case ("GET", "transcript"):
            if ep.hasTranscript { return DemoReply.ok(["words": Self.makeTranscript()]) }
            return DemoReply.failure(404, "No transcript yet")
        case ("GET", "setup"):
            return DemoReply.ok([
                "status": ep.fields["setup_status"] ?? "none", "source": "auto",
                "setup": (ep.setup as Any?) ?? NSNull(), "swap_speakers": ep.swapSpeakers, "files": DemoJSON(),
            ])
        case ("POST", "setup"):
            let action = json["action"] as? String ?? ""
            if action == "confirm" {
                ep.fields["setup_status"] = "confirmed"
            } else if action == "swap" {
                ep.swapSpeakers = ep.swapSpeakers == 1 ? 0 : 1
            } else {
                return DemoReply.failure(400, "action must be confirm or swap")
            }
            return DemoReply.ok(["ok": true])
        case ("GET", "edit"):
            return DemoReply.ok([
                "status": ep.fields["edit_status"] ?? "none", "stage": NSNull(), "error": NSNull(),
                "profile": "balanced", "meta": (ep.editMeta as Any?) ?? NSNull(), "cuts": ep.editCuts,
                "restored": ep.restored, "added": ep.added, "video": false, "srt": false, "generation": 0,
            ])
        case ("PATCH", "edit"):
            if let meta = json["meta"] as? DemoJSON { ep.editMeta = meta }
            if let restored = json["restored"] as? [Any] { ep.restored = restored }
            if let added = json["added"] as? [Any] { ep.added = added }
            return DemoReply.ok(["ok": true])
        case ("POST", "clips"):
            return makeClip(ep, json)
        case ("POST", "reprocess"):
            let mode = json["mode"] as? String ?? "clips"
            ep.fields["status"] = "processing"
            ep.fields["stage"] = mode == "render" ? "rendering" : "transcribing"
            ep.fields["error"] = NSNull()
            return DemoReply.ok(["status": "queued"])
        case ("GET", "script"):
            return scriptReply(ep)
        case ("PATCH", "script"):
            return patchScript(ep, json)
        case ("POST", "script"):
            guard rest.count == 2 else { return DemoReply.failure(404, "Not found") }
            if rest[1] == "revise" { return revise(ep, json) }
            if rest[1] == "approve" { return approve(ep) }
            return DemoReply.failure(404, "Not found")
        default:
            return DemoReply.failure(404, "Not found")
        }
    }

    // MARK: Edit time

    private static let editScreens: Set<String> = ["script", "clips", "clip_editor", "full_episode", "export", "setup"]

    private func addEditTime(_ ep: DemoEpisode, _ json: DemoJSON) -> DemoReply {
        guard let screen = json["screen"] as? String, Self.editScreens.contains(screen) else {
            return DemoReply.failure(400, "Unknown screen")
        }
        let seconds: Double = (json["seconds"] as? Double) ?? Double(json["seconds"] as? Int ?? 0)
        guard seconds > 0, seconds <= 3600 else {
            return DemoReply.failure(400, "seconds must be more than 0 and at most 3600")
        }
        var totals: [String: Double] = ep.fields["edit_seconds"] as? [String: Double] ?? [:]
        totals[screen] = (totals[screen] ?? 0) + seconds
        ep.fields["edit_seconds"] = totals
        return DemoReply.ok(["edit_seconds": totals])
    }

    // MARK: Script

    private func scriptReply(_ ep: DemoEpisode) -> DemoReply {
        guard var doc = ep.script else { return DemoReply.ok(["status": "none", "script": NSNull()]) }
        if let since = ep.scriptWritingSince {
            if Date().timeIntervalSince(since) > 4 {
                ep.scriptWritingSince = nil
                ep.fields["script_status"] = "proposed"
                ep.fields["status"] = "waiting_review"
            }
        }
        let status: String = ep.fields["script_status"] as? String ?? "none"
        if status == "writing" {
            // While the AI "writes", the old script stays; the app only needs the status.
            return DemoReply.ok(["status": "writing", "script": doc["script"] ?? NSNull()])
        }
        doc["status"] = status
        return DemoReply.ok(["status": status, "script": doc["script"] ?? NSNull()])
    }

    private func patchScript(_ ep: DemoEpisode, _ json: DemoJSON) -> DemoReply {
        guard var doc = ep.script, var script = doc["script"] as? DemoJSON else {
            return DemoReply.failure(409, "No script to edit")
        }
        if let decisions = json["decisions"] as? DemoJSON {
            for key in ["tangents", "reels"] {
                guard var items = script[key] as? [Any] else { continue }
                for i in 0..<items.count {
                    guard var item = items[i] as? DemoJSON, let id = item["id"] as? String,
                          let value = decisions[id] else { continue }
                    item["decision"] = value
                    items[i] = item
                }
                script[key] = items
            }
        }
        if let add = json["add_reel"] as? DemoJSON {
            guard ep.fields["script_status"] as? String == "proposed" else {
                return DemoReply.failure(409, "The script is not waiting for review")
            }
            var reels: [Any] = script["reels"] as? [Any] ?? []
            let reel: DemoJSON = [
                "id": "u\(reels.count + 1)", "start": add["start"] ?? 0, "end": add["end"] ?? 0,
                "title": add["title"] ?? "", "hook": "", "reason": "Added by you", "decision": "make", "score": NSNull(),
            ]
            reels.append(reel)
            script["reels"] = reels
        }
        if let title = json["title"] as? String { script["title"] = title }
        if let chapters = json["chapters"] as? [Any] { script["chapters"] = chapters }
        doc["script"] = script
        ep.script = doc
        return DemoReply.ok(["status": ep.fields["script_status"] ?? "proposed", "script": script])
    }

    private func revise(_ ep: DemoEpisode, _ json: DemoJSON) -> DemoReply {
        let feedback = (json["feedback"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if feedback.isEmpty { return DemoReply.failure(400, "feedback must be 1 to 2000 characters") }
        ep.fields["script_status"] = "writing"
        ep.scriptWritingSince = Date()
        return DemoReply.ok(["status": "queued", "script_status": "writing"])
    }

    private func approve(_ ep: DemoEpisode) -> DemoReply {
        guard ep.fields["script_status"] as? String == "proposed" else {
            return DemoReply.failure(409, "There is no script waiting for approval")
        }
        ep.fields["script_status"] = "approved"
        ep.fields["status"] = "processing"
        ep.fields["stage"] = "clipping"
        return DemoReply.ok(["script_status": "approved", "status": "queued"])
    }

    // MARK: Clips

    /// POST /api/episodes/:id/clips: a clip made from a transcript selection (task 24).
    private func makeClip(_ ep: DemoEpisode, _ json: DemoJSON) -> DemoReply {
        let start: Double = (json["start_s"] as? Double) ?? Double(json["start_s"] as? Int ?? 0)
        let end: Double = (json["end_s"] as? Double) ?? Double(json["end_s"] as? Int ?? 0)
        guard end - start >= 5, end - start <= 120 else { return DemoReply.failure(400, "Length must be 5 to 120 seconds") }
        let n = ep.clips.count + 1
        let clip: DemoJSON = [
            "id": "\(ep.id)-m\(n)", "key": "m\(n)", "start_s": start, "end_s": end,
            "title": json["title"] ?? "", "hook": "", "caption": "", "category": "other", "score": NSNull(),
            "layout": "active_speaker", "reason": "Made from the transcript", "decision": NSNull(),
            "subtitle_overrides": [String: String](), "render_status": NSNull(), "version": 1, "has_poster": false,
        ]
        ep.clips.append(clip)
        return DemoReply.ok(["clip": clip], status: 201)
    }

    private func patchClip(_ clipId: String, _ json: DemoJSON) -> DemoReply {
        for ep in episodes {
            guard let i = ep.clips.firstIndex(where: { $0["id"] as? String == clipId }) else { continue }
            var clip = ep.clips[i]
            for key in ["start_s", "end_s", "layout", "hook", "caption", "subtitle_overrides"] {
                if let value = json[key] { clip[key] = value }
            }
            let version: Int = clip["version"] as? Int ?? 1
            clip["version"] = version + 1
            ep.clips[i] = clip
            return DemoReply.ok(clip)
        }
        return DemoReply.failure(404, "Clip not found")
    }

    /// Task 23 / task 22: the posted date on a clip (NSNull clears it).
    private func markPosted(_ clipId: String, _ value: Any) -> DemoReply {
        for ep in episodes {
            guard let i = ep.clips.firstIndex(where: { $0["id"] as? String == clipId }) else { continue }
            ep.clips[i]["posted_at"] = value
            return DemoReply.ok(["ok": true])
        }
        return DemoReply.failure(404, "Clip not found")
    }

    private func decide(_ clipId: String, _ json: DemoJSON) -> DemoReply {
        for ep in episodes {
            guard let i = ep.clips.firstIndex(where: { $0["id"] as? String == clipId }) else { continue }
            ep.clips[i]["decision"] = json["decision"] ?? NSNull()
            return DemoReply.ok(["ok": true])
        }
        return DemoReply.failure(404, "Clip not found")
    }
}

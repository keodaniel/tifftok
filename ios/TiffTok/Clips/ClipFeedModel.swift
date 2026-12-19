import AVFoundation
import Combine
import SwiftUI
import TiffTokCore
import UIKit

/// A clip as the phone shows it: the server's edited values win over the bundle's.
struct ClipState: Identifiable, Equatable {
    var id: String
    var key: String?
    var title: String
    var score: Double?
    var reason: String?
    var settings: ClipSettings
    var caption: String
    var decision: String?
    /// When the Reel was marked as posted (the server's date, else this phone's).
    var postedAt: Date?

    var duration: Double { max(0, settings.end - settings.start) }
    var isKept: Bool { decision == "approved" }
}

/// Reads the server's ISO 8601 dates, with or without fractional seconds.
enum ISODate {
    static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let plain = ISO8601DateFormatter()
        if let d = plain.date(from: text) { return d }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return frac.date(from: text)
    }

    static func string(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}

enum VideoState {
    case loading(OpeningStatus)
    case ready
    case unavailable(String)
}

@MainActor
final class ClipFeedModel: ObservableObject {
    let episodeId: String
    let assetId: String
    private(set) var bundle: EditBundle

    @Published var clips: [ClipState] = []
    @Published var video: VideoState = .loading(.opening)
    /// Bumped by Try again; the screen's task restarts on it, cancelling the stuck request.
    @Published private(set) var videoAttempt = 0
    @Published private(set) var previews: [String: BuiltClip] = [:]
    /// Still frames shown while a preview builds, so a card is never an empty box.
    @Published private(set) var posters: [String: UIImage] = [:]
    /// Clips whose preview could not be built (the card offers Try again).
    @Published private(set) var failedPreviews: Set<String> = []
    @Published var share: ShareItem?
    @Published var message: String?

    /// Clips whose cards are on screen: their previews are rebuilt whenever they are cleared.
    private var wanted: Set<String> = []
    private var building: Set<String> = []
    private var asset: AVAsset?
    private var info: VideoInfo?
    let style: CaptionStyle
    /// Saves kept Reels to Photos (task 23).
    private(set) var queue: ReelExportQueue!
    private var queueChanges: AnyCancellable?

    init(episodeId: String, assetId: String, bundle: EditBundle, serverClips: [Clip],
         style: CaptionStyle = .standard, showName: String = "") {
        self.style = style
        self.episodeId = episodeId
        self.assetId = assetId
        self.bundle = bundle
        self.clips = Self.merge(bundle: bundle, serverClips: serverClips)
        self.queue = ReelExportQueue(episodeId: episodeId, albumName: showName) { [weak self] settings in
            guard let self else { throw MediaError.assetMissing }
            return try await self.build(settings)
        }
        // The cards and the header redraw as the queue moves.
        queueChanges = queue.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    static func merge(bundle: EditBundle, serverClips: [Clip]) -> [ClipState] {
        func state(_ api: Clip, _ b: Clip?) -> ClipState {
            let layout = api.layout ?? b?.layout ?? "active_speaker"
            let settings = ClipSettings(
                start: api.start, end: api.end, layout: layout,
                hook: api.hook ?? b?.hook ?? "",
                overrides: api.subtitleOverrides ?? [:])
            return ClipState(
                id: api.id, key: api.key ?? b?.key,
                title: api.title.isEmpty ? (b?.title ?? "") : api.title,
                score: api.score ?? b?.score, reason: api.reason ?? b?.reason,
                settings: settings, caption: api.caption ?? b?.caption ?? "",
                decision: api.decision,
                postedAt: ISODate.parse(api.postedAt) ?? ReelStore.shared.postedAt(api.id))
        }
        if serverClips.isEmpty {
            return bundle.clips.map { state($0, $0) }
        }
        return serverClips.map { api in
            let match = bundle.clips.first { b in
                if let k = api.key, let bk = b.key { return k == bk }
                return b.id == api.id
            }
            return state(api, match)
        }
    }

    /// Called when the episode reloads (pull to refresh).
    func update(bundle: EditBundle, serverClips: [Clip]) {
        self.bundle = bundle
        let fresh = Self.merge(bundle: bundle, serverClips: serverClips)
        if fresh != clips {
            clips = fresh
            previews.removeAll()
            posters.removeAll()
            rebuildWanted()
        }
    }

    func clip(_ id: String) -> ClipState? { clips.first { $0.id == id } }

    // MARK: Original video

    func loadVideo() async {
        if case .ready = video { return }
        let attempt = videoAttempt
        video = .loading(.opening)
        do {
            let (a, i) = try await OriginalVideo.open(localId: assetId) { [weak self] status in
                guard let self, self.videoAttempt == attempt, case .loading = self.video else { return }
                self.video = .loading(status)
            }
            guard videoAttempt == attempt else { return }
            asset = a
            info = i
            video = .ready
        } catch {
            // Try again (or leaving the screen) cancels this attempt; the next one owns the state.
            if error is CancellationError || Task.isCancelled || videoAttempt != attempt { return }
            video = .unavailable(friendlyMessage(for: error))
        }
    }

    /// Try again: drops the current request and asks Photos afresh, for both tabs (task 28).
    func retryVideo() {
        if case .ready = video { return }
        AppLog.info(.media, "Try again on opening the original video")
        VideoLoader.restart(localId: assetId)
        video = .loading(.opening)
        videoAttempt += 1
    }

    // MARK: Previews

    func build(_ settings: ClipSettings) async throws -> BuiltClip {
        guard let asset, let info else { throw MediaError.assetMissing }
        return try await ClipComposition.build(asset: asset, info: info, bundle: bundle, settings: settings, style: style)
    }

    func ensurePreview(_ id: String) async {
        wanted.insert(id)
        guard previews[id] == nil, !building.contains(id), let state = clip(id), case .ready = video else { return }
        building.insert(id)
        failedPreviews.remove(id)
        defer { building.remove(id) }
        if posters[id] == nil, let asset {
            let start = state.settings.start
            Task { [weak self] in
                let image = await FaceScanner.still(asset: asset, at: start, maxWidth: 540)
                if let image, self?.posters[id] == nil { self?.posters[id] = image }
            }
        }
        do {
            let built = try await build(state.settings)
            // Ignore the result when the clip was edited again while this built.
            if previews[id] == nil, clip(id)?.settings == state.settings {
                previews[id] = built
            } else if previews[id] == nil {
                building.remove(id)
                await ensurePreview(id)
            }
        } catch {
            failedPreviews.insert(id)
        }
    }

    func retryPreview(_ id: String) {
        failedPreviews.remove(id)
        Task { await ensurePreview(id) }
    }

    func dropPreview(_ id: String) {
        wanted.remove(id)
        previews[id] = nil
    }

    private func rebuildWanted() {
        for id in wanted {
            Task { await self.ensurePreview(id) }
        }
    }

    // MARK: Decisions

    func decide(_ id: String, _ decision: String?, auth: AuthStore) async {
        if auth.blockedByReadOnly() { return }
        guard let idx = clips.firstIndex(where: { $0.id == id }) else { return }
        let before = clips[idx].decision
        clips[idx].decision = decision
        do {
            try await auth.makeClient().decide(clipId: id, decision: decision)
        } catch {
            auth.handle(error)
            if let i = clips.firstIndex(where: { $0.id == id }) { clips[i].decision = before }
            message = "Couldn't save that choice. Check your connection and try again."
        }
    }

    // MARK: Saving edits

    /// Sends the changed fields; returns an error message to show, or nil on success.
    func save(_ id: String, settings: ClipSettings, caption: String, auth: AuthStore) async -> String? {
        if auth.blockedByReadOnly() { return AuthStore.readOnlyMessage }
        guard let old = clip(id) else { return "That clip is gone." }
        var fields: [String: JSONValue] = [:]
        if settings.start != old.settings.start { fields["start_s"] = .number(settings.start) }
        if settings.end != old.settings.end { fields["end_s"] = .number(settings.end) }
        if settings.layout != old.settings.layout { fields["layout"] = .string(settings.layout) }
        if settings.hook != old.settings.hook { fields["hook"] = .string(settings.hook) }
        if caption != old.caption { fields["caption"] = .string(caption) }
        if settings.overrides != old.settings.overrides {
            var obj: [String: JSONValue] = [:]
            for (k, v) in settings.overrides { obj[k] = .string(v) }
            fields["subtitle_overrides"] = .object(obj)
        }
        if fields.isEmpty { return nil }
        do {
            _ = try await auth.makeClient().patchClip(id, fields: fields)
        } catch let error as APIError {
            auth.handle(error)
            if case .server(let status, _) = error, status == 409 {
                return "This episode is busy right now. Try saving again in a minute."
            }
            return friendlyMessage(for: error)
        } catch {
            return "Couldn't save. Check your connection and try again."
        }
        if let i = clips.firstIndex(where: { $0.id == id }) {
            clips[i].settings = settings
            clips[i].caption = caption
        }
        previews[id] = nil
        posters[id] = nil
        // The card is still on screen behind the editor: bring its preview back.
        wanted.insert(id)
        Task { await self.ensurePreview(id) }
        return nil
    }

    // MARK: Saving and posting Reels (task 23)

    var keptCount: Int { clips.filter(\.isKept).count }

    func fingerprint(_ state: ClipState) -> String {
        ReelExportPlan.fingerprint(
            start: state.settings.start, end: state.settings.end, layout: state.settings.layout,
            hook: state.settings.hook, overrides: state.settings.overrides, caption: state.caption,
            style: String(describing: style))
    }

    func job(_ id: String) -> ReelJob? {
        guard let state = clip(id) else { return nil }
        return ReelJob(clipId: id, title: state.title, settings: state.settings,
                       caption: state.caption, fingerprint: fingerprint(state))
    }

    private var candidates: [ReelCandidate] {
        clips.map { ReelCandidate(id: $0.id, decision: $0.decision, fingerprint: fingerprint($0)) }
    }

    /// Kept Reels not saved yet, or edited since they were.
    var pendingIds: [String] {
        ReelExportPlan.pending(candidates, saved: ReelStore.shared.fingerprints(episodeId: episodeId))
    }

    /// True when the kept Reel's latest version is in Photos.
    func isSaved(_ id: String) -> Bool {
        guard let state = clip(id), let saved = ReelStore.shared.reel(id) else { return false }
        return saved.fingerprint == fingerprint(state)
    }

    /// "Save all to Photos": every kept Reel that isn't saved in its latest version.
    func saveAllKept() {
        guard case .ready = video else {
            message = "The original video isn't open yet. Try again in a moment."
            return
        }
        let jobs = pendingIds.compactMap { job($0) }
        if jobs.isEmpty { return }
        queue.start(jobs)
    }

    /// Marks a Reel as posted (or not). Saved on this phone at once; the server learns it too.
    func setPosted(_ id: String, posted: Bool, auth: AuthStore) async {
        if auth.blockedByReadOnly() { return }
        guard let idx = clips.firstIndex(where: { $0.id == id }) else { return }
        let date: Date? = posted ? Date() : nil
        clips[idx].postedAt = date
        ReelStore.shared.setPosted(id, at: date)
        do {
            try await auth.makeClient().markPosted(clipId: id, postedAt: date.map(ISODate.string))
        } catch let error as APIError {
            // Until the server has the posted endpoint (404) the phone's record is the record.
            if case .server(let status, _) = error, status == 404 { return }
            auth.handle(error)
            if error == .signedOut { return }
            message = "Saved on this phone. It will show on other devices once you're back online."
        } catch {
            // Offline: the phone keeps it.
        }
    }
}

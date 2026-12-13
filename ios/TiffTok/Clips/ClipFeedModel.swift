import AVFoundation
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

    var duration: Double { max(0, settings.end - settings.start) }
}

enum VideoState {
    case loading
    case ready
    case unavailable(String)
}

@MainActor
final class ClipFeedModel: ObservableObject {
    let episodeId: String
    let assetId: String
    private(set) var bundle: EditBundle

    @Published var clips: [ClipState] = []
    @Published var video: VideoState = .loading
    @Published private(set) var previews: [String: BuiltClip] = [:]
    @Published var exportingId: String?
    @Published var exportProgress: Double = 0
    @Published var share: ShareItem?
    @Published var message: String?

    private var asset: AVAsset?
    private var info: VideoInfo?
    let style: CaptionStyle

    init(episodeId: String, assetId: String, bundle: EditBundle, serverClips: [Clip],
         style: CaptionStyle = .standard) {
        self.style = style
        self.episodeId = episodeId
        self.assetId = assetId
        self.bundle = bundle
        self.clips = Self.merge(bundle: bundle, serverClips: serverClips)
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
                decision: api.decision)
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
        }
    }

    func clip(_ id: String) -> ClipState? { clips.first { $0.id == id } }

    // MARK: Original video

    func loadVideo() async {
        if case .ready = video { return }
        video = .loading
        do {
            try await VideoLoader.ensureAccess()
            let a = try await VideoLoader.requestAsset(localId: assetId)
            let i = try await VideoLoader.info(a)
            asset = a
            info = i
            video = .ready
        } catch {
            video = .unavailable(error.localizedDescription)
        }
    }

    // MARK: Previews

    func build(_ settings: ClipSettings) async throws -> BuiltClip {
        guard let asset, let info else { throw MediaError.assetMissing }
        return try await ClipComposition.build(asset: asset, info: info, bundle: bundle, settings: settings, style: style)
    }

    func ensurePreview(_ id: String) async {
        guard previews[id] == nil, let state = clip(id), case .ready = video else { return }
        do {
            let built = try await build(state.settings)
            if previews[id] == nil { previews[id] = built }
        } catch {
            message = error.localizedDescription
        }
    }

    func dropPreview(_ id: String) {
        previews[id] = nil
    }

    // MARK: Decisions

    func decide(_ id: String, _ decision: String?, auth: AuthStore) async {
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
            return error.localizedDescription
        } catch {
            return "Couldn't save. Check your connection and try again."
        }
        if let i = clips.firstIndex(where: { $0.id == id }) {
            clips[i].settings = settings
            clips[i].caption = caption
        }
        previews[id] = nil
        return nil
    }

    // MARK: Export

    func export(_ id: String) async {
        guard exportingId == nil, let state = clip(id) else { return }
        exportingId = id
        exportProgress = 0
        defer { exportingId = nil }
        do {
            let built = try await build(state.settings)
            let url = try await ClipExporter.export(built, name: state.title) { [weak self] p in
                self?.exportProgress = p
            }
            if !state.caption.isEmpty { UIPasteboard.general.string = state.caption }
            share = ShareItem(url: url, caption: state.caption)
        } catch {
            message = error.localizedDescription
        }
    }
}

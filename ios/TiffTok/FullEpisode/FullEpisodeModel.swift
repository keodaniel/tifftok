import AVFoundation
import SwiftUI
import TiffTokCore
import UIKit

/// A chapter being edited: time as "m:ss" text.
struct ChapterRow: Identifiable, Equatable {
    let id = UUID()
    var time: String
    var title: String
}

struct TranscriptWord: Equatable {
    let index: Int
    let text: String
    let start: Double
    /// The cut this word belongs to (filler or off-topic stretch), if any.
    let cutId: String?
}

enum TranscriptItem {
    case word(TranscriptWord)
    case pause(Cut)
}

struct TranscriptParagraph: Identifiable {
    let id: Int
    let speaker: String?
    let start: Double
    var items: [TranscriptItem]
}

struct MetaDraft: Equatable {
    var title: String
    var summary: String
    var rows: [String]
}

struct ExportShare: Identifiable {
    let id = UUID()
    let urls: [URL]
}

func clockText(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded()))
    let h = s / 3600
    let m = (s % 3600) / 60
    let r = s % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, r) }
    return String(format: "%d:%02d", m, r)
}

/// "m:ss" or "h:mm:ss" (a bare number is seconds); nil when invalid.
func parseClockText(_ text: String) -> Double? {
    let t = text.trimmingCharacters(in: .whitespaces)
    let parts = t.split(separator: ":", omittingEmptySubsequences: false)
    guard !parts.isEmpty, parts.count <= 3 else { return nil }
    var total: Double = 0
    for (i, p) in parts.enumerated() {
        guard let n = Int(p), n >= 0 else { return nil }
        if i > 0 && n > 59 { return nil }
        total = total * 60 + Double(n)
    }
    return total
}

@MainActor
final class FullEpisodeModel: ObservableObject {
    let episodeId: String
    let assetId: String?
    let bundle: EditBundle
    let names: HostNames

    // Cuts and the edit
    @Published private(set) var restored: Set<String> = [] { didSet { keep = computeKeep() } }
    /// Keep ranges (source seconds) after the user's restores.
    @Published private(set) var keep: [[Double]] = []
    @Published private(set) var paragraphs: [TranscriptParagraph] = []
    @Published private(set) var cuts: [Cut] { didSet { keep = computeKeep() } }
    @Published var message: String?

    // Meta draft
    @Published var title = ""
    @Published var summary = ""
    @Published var alternatives: [String] = []
    @Published var chapters: [ChapterRow] = []
    @Published private var baseline = MetaDraft(title: "", summary: "", rows: [])
    @Published private(set) var savingMeta = false

    // Preview and export
    @Published private(set) var videoReady = false
    @Published private(set) var videoError: String?
    @Published private(set) var building = false
    @Published private(set) var built: BuiltClip?
    @Published var exporting = false
    @Published var exportProgress: Double = 0
    @Published var share: ExportShare?
    @Published private(set) var podcastExporting = false
    @Published private(set) var podcastProgress: Double = 0
    /// The last podcast file, so it can be shared again without exporting twice.
    @Published private(set) var lastPodcast: URL?
    /// The "how long would this have taken you before?" sheet.
    @Published var askCapcut = false
    let player = AVPlayer()
    private var podcastTask: Task<Void, Never>?
    private var capcutMinutes: Int?
    private var capcutPending = false

    private var rawMeta: [String: JSONValue]?
    private var asset: AVAsset?
    private var info: VideoInfo?
    private var rebuildTask: Task<Void, Never>?
    private var patchTask: Task<Void, Never>?

    init(episodeId: String, assetId: String?, bundle: EditBundle, names: HostNames) {
        self.episodeId = episodeId
        self.assetId = assetId
        self.bundle = bundle
        self.names = names
        self.cuts = bundle.edit?.cuts ?? []
        self.restored = Self.flaggedRestored(cuts)
        self.keep = computeKeep()
        applyMeta(bundle.meta)
        rebuildParagraphs()
    }

    private var draft: MetaDraft {
        MetaDraft(title: title, summary: summary, rows: chapters.map { "\($0.time)|\($0.title)" })
    }

    /// True when the title, summary or chapters differ from what was loaded or last saved.
    var metaDirty: Bool { draft != baseline }

    // MARK: Totals

    var sourceDuration: Double {
        bundle.edit?.sourceDuration ?? bundle.episode.duration ?? bundle.transcript.last?.end ?? 0
    }

    private func computeKeep() -> [[Double]] {
        let base: [[Double]] = bundle.edit?.keep ?? []
        // Start from the keep ranges without any cut, then add the ones that are restored.
        var trimmed: [[Double]] = base
        for c in cuts { trimmed = Self.subtract(trimmed, from: c.start, to: c.end) }
        var plain: [Cut] = cuts
        for i in plain.indices { plain[i].restored = false }
        return EditMath.applyingRestored(keep: trimmed, cuts: plain, restored: restored)
    }

    var editedDuration: Double { EditMath.duration(keep) }
    var removed: Double { max(0, sourceDuration - editedDuration) }

    var totalsLine: String {
        "\(clockText(sourceDuration)) \u{2192} \(clockText(editedDuration)) \u{00B7} \(clockText(removed)) removed"
    }

    var hasEdit: Bool { bundle.edit != nil && !(bundle.edit?.keep.isEmpty ?? true) }

    private static func flaggedRestored(_ cuts: [Cut]) -> Set<String> {
        Set(cuts.filter { $0.restored == true }.map { $0.id })
    }

    private static func subtract(_ ranges: [[Double]], from a: Double, to b: Double) -> [[Double]] {
        var out: [[Double]] = []
        for r in ranges {
            if r[1] <= a || r[0] >= b {
                out.append(r)
                continue
            }
            if r[0] < a { out.append([r[0], a]) }
            if r[1] > b { out.append([b, r[1]]) }
        }
        return out
    }

    // MARK: Loading

    /// Fetches restores and meta edits from the server.
    func load(auth: AuthStore) async {
        if let detail = try? await auth.makeClient().episode(episodeId) {
            capcutMinutes = detail.episode.capcutMinutes
        }
        do {
            let state = try await auth.makeClient().edit(episodeId)
            if bundle.edit == nil, let serverCuts = state.cuts, !serverCuts.isEmpty {
                cuts = serverCuts
            }
            restored = Set(state.restored).union(Self.flaggedRestored(cuts))
            if !metaDirty, let meta = state.meta, meta.title != nil || meta.summary != nil {
                applyMeta(meta)
            }
            rawMeta = state.rawMeta
            rebuildParagraphs()
            scheduleRebuild()
        } catch is CancellationError {
            return
        } catch {
            auth.handle(error)
        }
    }

    private func applyMeta(_ meta: EpisodeMeta?) {
        title = meta?.title ?? ""
        summary = meta?.summary ?? ""
        alternatives = meta?.alternatives ?? []
        let rows: [ChapterRow] = (meta?.chapters ?? []).map { ChapterRow(time: clockText($0.at), title: $0.title) }
        chapters = rows
        baseline = draft
    }

    func speakerName(_ label: String?) -> String? {
        guard let label, !label.isEmpty else { return nil }
        let side = bundle.setup?.voices?[label]
        if side == "left" { return names.left }
        if side == "right" { return names.right }
        return nil
    }

    // MARK: Transcript

    private func rebuildParagraphs() {
        let words = bundle.transcript
        let wordCuts: [Cut] = cuts.filter { $0.kind != "pause" }.sorted { $0.start < $1.start }
        let pauses: [Cut] = cuts.filter { $0.kind == "pause" }.sorted { $0.start < $1.start }
        var pauseIdx = 0
        var out: [TranscriptParagraph] = []
        var items: [TranscriptItem] = []
        var speaker: String?
        var paraStart: Double = 0
        var wordsInPara = 0
        var prevEnd: Double = 0

        func flush() {
            if !items.isEmpty {
                out.append(TranscriptParagraph(id: out.count, speaker: speaker, start: paraStart, items: items))
            }
            items = []
            wordsInPara = 0
        }

        for (i, w) in words.enumerated() {
            let text = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let changedSpeaker: Bool = !items.isEmpty && w.speaker != speaker
            let longRun: Bool = wordsInPara >= 90 && (prevEnd + 0.4 < w.start || wordsInPara >= 160)
            if changedSpeaker || longRun { flush() }
            if items.isEmpty {
                speaker = w.speaker
                paraStart = w.start
            }
            while pauseIdx < pauses.count && pauses[pauseIdx].start < w.start - 0.005 {
                if !items.isEmpty { items.append(.pause(pauses[pauseIdx])) }
                pauseIdx += 1
            }
            let mid: Double = (w.start + w.end) / 2
            var cutId: String?
            for c in wordCuts {
                if c.start > mid { break }
                if mid < c.end { cutId = c.id; break }
            }
            items.append(.word(TranscriptWord(index: i, text: text, start: w.start, cutId: cutId)))
            wordsInPara += 1
            prevEnd = w.end
        }
        while pauseIdx < pauses.count {
            if !items.isEmpty { items.append(.pause(pauses[pauseIdx])) }
            pauseIdx += 1
        }
        flush()
        paragraphs = out
    }

    func isCutActive(_ id: String) -> Bool { !restored.contains(id) }

    /// Puts a cut back, or cuts it again. Saves in the background; undoes the change when saving fails.
    func toggle(cutId: String, auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        let before = restored
        if restored.contains(cutId) { restored.remove(cutId) } else { restored.insert(cutId) }
        scheduleRebuild()
        let ids = Array(restored)
        patchTask?.cancel()
        patchTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await auth.makeClient().patchRestored(self.episodeId, restored: ids)
            } catch is CancellationError {
                return
            } catch {
                auth.handle(error)
                self.restored = before
                self.message = "Couldn't save that change. Check your connection and try again."
                self.scheduleRebuild()
            }
        }
    }

    // MARK: Meta

    func addChapter() {
        let last = chapters.last.flatMap { parseClockText($0.time) } ?? 0
        let next: Double = chapters.isEmpty ? 0 : last + 60
        chapters.append(ChapterRow(time: clockText(next), title: ""))
    }

    func removeChapter(_ id: UUID) {
        chapters.removeAll { $0.id == id }
    }

    func pickTitle(_ t: String) {
        title = t
    }

    /// A message about what stops saving, or nil when the draft is fine.
    var metaProblem: String? {
        if title.count > 200 { return "The title is too long (200 characters at most)." }
        if summary.count > 5000 { return "The summary is too long." }
        var prev: Double?
        for row in chapters {
            guard let at = parseClockText(row.time) else { return "Use m:ss for chapter times." }
            if row.title.trimmingCharacters(in: .whitespaces).isEmpty { return "Every chapter needs a title." }
            if let p = prev, at < p { return "Chapters must be in time order." }
            prev = at
        }
        return nil
    }

    private func currentMeta() -> EpisodeMeta {
        let parsed: [Chapter] = chapters.map {
            Chapter(at: parseClockText($0.time) ?? 0, title: $0.title.trimmingCharacters(in: .whitespaces))
        }
        return EpisodeMeta(title: title, alternatives: alternatives, summary: summary, chapters: parsed)
    }

    func saveMeta(auth: AuthStore) async {
        if auth.blockedByReadOnly() { return }
        guard metaDirty, metaProblem == nil, !savingMeta else { return }
        savingMeta = true
        defer { savingMeta = false }
        let meta = currentMeta()
        do {
            try await auth.makeClient().patchMeta(episodeId, meta: meta, base: rawMeta)
            baseline = draft
            message = "Saved."
        } catch {
            auth.handle(error)
            message = "Couldn't save. Check your connection and try again."
        }
    }

    /// Summary, a blank line, then one `m:ss Title` line per chapter.
    var descriptionText: String {
        var blocks: [String] = []
        let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty { blocks.append(s) }
        let lines: [String] = chapters.compactMap { row in
            guard let at = parseClockText(row.time) else { return nil }
            let t = row.title.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : "\(clockText(at)) \(t)"
        }
        if !lines.isEmpty { blocks.append(lines.joined(separator: "\n")) }
        return blocks.joined(separator: "\n\n")
    }

    // MARK: Preview

    func loadVideo() async {
        guard let assetId, asset == nil else { return }
        do {
            try await VideoLoader.ensureAccess()
            let a = try await VideoLoader.requestAsset(localId: assetId)
            let i = try await VideoLoader.info(a)
            asset = a
            info = i
            videoReady = true
            scheduleRebuild()
        } catch {
            videoError = friendlyMessage(for: error)
        }
    }

    func scheduleRebuild() {
        guard videoReady else { return }
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.rebuildNow()
        }
    }

    private func rebuildNow() async {
        guard let asset, let info, hasEdit else { return }
        building = true
        defer { building = false }
        do {
            let result = try await EpisodeComposition.build(asset: asset, info: info, bundle: bundle, keep: keep)
            if Task.isCancelled { return }
            let position = player.currentTime()
            let wasPlaying = player.rate > 0
            built = result
            player.replaceCurrentItem(with: result.makePlayerItem())
            if position.isValid && position.seconds > 0 {
                let limit: Double = max(0, result.duration - 0.5)
                let target: Double = min(position.seconds, limit)
                await player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
            }
            if wasPlaying { player.play() }
            videoError = nil
        } catch is CancellationError {
            return
        } catch {
            videoError = friendlyMessage(for: error)
        }
    }

    func seek(editedSeconds: Double) {
        let t = CMTime(seconds: max(0, editedSeconds), preferredTimescale: 600)
        player.seek(to: t)
    }

    func seek(sourceSeconds: Double) {
        seek(editedSeconds: EditMath.sourceToEdited(sourceSeconds, keep: keep))
    }

    // MARK: Export

    func export(auth: AuthStore) async {
        guard !exporting, !podcastExporting, let built else { return }
        exporting = true
        exportProgress = 0
        player.pause()
        EditTimer.shared.screenAppeared(episodeId: episodeId, screen: .export)
        defer {
            exporting = false
            EditTimer.shared.screenDisappeared(episodeId: episodeId, screen: .export)
        }
        do {
            let video = try await ClipExporter.export(built, name: "episode") { [weak self] p in
                self?.exportProgress = p
            }
            let dir = FileManager.default.temporaryDirectory
            let srtURL = dir.appendingPathComponent("episode.srt")
            let textURL = dir.appendingPathComponent("description.txt")
            let srt = Srt.make(words: bundle.transcript, keep: keep, hidden: bundle.edit?.hidden ?? [])
            try srt.write(to: srtURL, atomically: true, encoding: .utf8)
            try descriptionText.write(to: textURL, atomically: true, encoding: .utf8)
            share = ExportShare(urls: [video, srtURL, textURL])
            noteExportSucceeded(auth: auth)
        } catch {
            message = friendlyMessage(for: error)
        }
    }

    // MARK: Podcast export

    /// True once the original video is open, which the audio export reads from.
    var canExportPodcast: Bool { asset != nil && hasEdit }

    /// Chapters as the draft has them (edited-episode time).
    private func draftChapters() -> [Chapter] {
        chapters.compactMap { row in
            guard let at = parseClockText(row.time) else { return nil }
            return Chapter(at: at, title: row.title.trimmingCharacters(in: .whitespaces))
        }
    }

    func startPodcastExport(auth: AuthStore, artist: String, targetLufs: Double) {
        guard !podcastExporting, !exporting, let asset, hasEdit else { return }
        podcastExporting = true
        podcastProgress = 0
        message = nil
        player.pause()
        EditTimer.shared.screenAppeared(episodeId: episodeId, screen: .export)
        let name: String = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = PodcastExportRequest(
            keep: keep, sourceDuration: info?.duration ?? sourceDuration, loudness: bundle.loudness,
            targetLufs: targetLufs, title: name.isEmpty ? (bundle.episode.title ?? "") : name,
            artist: artist, chapters: draftChapters(), fileName: name.isEmpty ? "episode" : name)
        podcastTask = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await PodcastExporter.export(asset: asset, request: request) { [weak self] p in
                    self?.podcastProgress = p
                }
                self.finishPodcast(url: url, request: request, auth: auth)
            } catch is CancellationError {
                self.endPodcast()
            } catch PodcastExportError.cancelled {
                self.endPodcast()
            } catch {
                self.message = friendlyMessage(for: error)
                self.endPodcast()
            }
        }
    }

    private func finishPodcast(url: URL, request: PodcastExportRequest, auth: AuthStore) {
        let marks = PodcastChapters.marks(request.chapters, total: editedDuration)
        let notes = PodcastNotes.make(title: request.title, summary: summary, chapters: marks)
        UIPasteboard.general.string = notes
        lastPodcast = url
        share = ExportShare(urls: [url])
        auth.showNotice("Show notes copied. Paste them into your podcast app.", icon: "doc.on.clipboard", seconds: 6)
        endPodcast()
        noteExportSucceeded(auth: auth)
    }

    private func endPodcast() {
        podcastExporting = false
        podcastTask = nil
        EditTimer.shared.screenDisappeared(episodeId: episodeId, screen: .export)
    }

    func cancelPodcast() {
        podcastTask?.cancel()
    }

    func sharePodcastAgain() {
        if let lastPodcast { share = ExportShare(urls: [lastPodcast]) }
    }

    // MARK: "How long would this have taken you before?"

    private func noteExportSucceeded(auth: AuthStore) {
        guard EditTimer.enabled, !auth.readOnly, capcutMinutes == nil,
              !LocalStore.shared.capcutAsked(forEpisode: episodeId) else { return }
        capcutPending = true
    }

    /// Call when the share sheet closes: the question comes next, once per episode.
    func shareClosed() {
        guard capcutPending else { return }
        capcutPending = false
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self else { return }
            // Asked once: closing the sheet by swiping it away counts as Skip.
            LocalStore.shared.setCapcutAsked(forEpisode: self.episodeId)
            self.askCapcut = true
        }
    }

    /// `minutes` is nil when the user skips.
    func answerCapcut(minutes: Int?, auth: AuthStore) async {
        askCapcut = false
        LocalStore.shared.setCapcutAsked(forEpisode: episodeId)
        guard let minutes, minutes >= 1, minutes <= 1440 else { return }
        capcutMinutes = minutes
        do {
            try await auth.makeClient().setCapcutMinutes(episodeId, minutes: minutes)
        } catch {
            auth.handle(error)
        }
    }
}

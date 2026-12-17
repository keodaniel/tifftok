import AVFoundation
import SwiftUI
import TiffTokCore
import UIKit

/// A chapter being edited: time as "m:ss" text (edited-episode time).
struct ChapterRow: Identifiable, Equatable {
    let id = UUID()
    var time: String
    var title: String
    /// The exact time the app last set (`time` is rounded to the second), so chapters that move with cuts don't drift.
    var exact: Double? = nil

    /// The chapter's time in seconds: the exact one while the text still shows it, else the typed text.
    var seconds: Double? {
        if let exact, clockText(exact) == time { return exact }
        return parseClockText(time)
    }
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
    /// What the user put back and cut themselves (task 24). Every change goes through `apply`, so it can be undone.
    @Published private(set) var decisions = EditDecisions() { didSet { decisionsChanged() } }
    /// Keep ranges (source seconds) after the user's decisions.
    @Published private(set) var keep: [[Double]] = []
    @Published private(set) var cuts: [Cut] { didSet { decisionsChanged() } }
    /// The transcript laid out for the editor; built once per transcript and set of pauses.
    @Published private(set) var document = TranscriptDocument(words: [])
    /// Bumped on every change to the decisions, so the editor restyles.
    @Published private(set) var styleVersion = 0
    @Published private(set) var history = EditHistory<EditDecisions>()
    private(set) var cutIndex = CutIndex(cut: [], kept: [])
    /// Plays the edited cut for the editor; its clock runs on edited time.
    private(set) lazy var playback: EditorPlayback = EditorPlayback(
        player: player,
        toSource: { [weak self] t in self.map { EditMath.editedToSource(t, keep: $0.keep) } ?? t },
        toPlayer: { [weak self] t in self.map { EditMath.sourceToEdited(t, keep: $0.keep) } ?? t })
    /// Keep ranges the current preview was built from (to hold the playhead on the same words after a change).
    private var builtKeep: [[Double]] = []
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
    /// What the preview shows until the original video is open (task 25, fix H).
    @Published private(set) var opening: OpeningStatus = .opening
    /// Bumped by Try again; the screen's task restarts on it, cancelling the stuck request.
    @Published private(set) var videoAttempt = 0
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
    private var metaSaveTask: Task<Void, Never>?
    /// Off while the server's decisions load, so saved chapters aren't moved twice.
    private var chaptersFollowCuts = true
    /// Chapter labels taken out with their stretch in this session (cut, or trimmed off by starting or ending
    /// at a chapter). A label comes back when its stretch is kept again (undo, Put back all), so the
    /// chapters and the transcript keep matching.
    private var removedChapters: [RemovedChapter] = []
    /// Set when a removed chapter's label came back with the last change, so it gets saved.
    private var chapterLabelsReturned: [String] = []

    private struct RemovedChapter {
        let title: String
        /// The stretch it covered, in recording (source) time.
        let start: Double
        let end: Double
        /// The chapter moved to 0:00 when this one went (the first chapter was cut): its own recording time.
        var displaced: (id: UUID, at: Double)?
    }

    init(episodeId: String, assetId: String?, bundle: EditBundle, names: HostNames) {
        self.episodeId = episodeId
        self.assetId = assetId
        self.bundle = bundle
        self.names = names
        self.cuts = bundle.edit?.cuts ?? []
        self.decisions = EditDecisions(restored: Self.flaggedRestored(cuts))
        decisionsChanged()
        applyMeta(bundle.meta)
        rebuildDocument()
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

    private func decisionsChanged() {
        let old = keep
        keep = decisions.keep(base: bundle.edit?.keep ?? [], suggested: cuts)
        cutIndex = CutIndex(suggested: cuts, decisions: decisions)
        styleVersion &+= 1
        if chaptersFollowCuts, !old.isEmpty, old != keep {
            moveChapters(from: old)
            returnChapterLabels()
        }
    }

    /// Where the episode starts and ends in the recording (source seconds).
    var startsAt: Double { keep.first?.first ?? 0 }
    var endsAt: Double { keep.last?.last ?? sourceDuration }
    /// Last moment of the recording, for "End here" and cutting the last chapter.
    private var recordingEnd: Double { max(sourceDuration, info?.duration ?? 0, endsAt) + 1 }

    /// "Starts 0:42 into the recording · ends 41:10", or nil when nothing is trimmed off either end.
    var trimLine: String? {
        let lead: Double = startsAt
        let tail: Double = max(0, sourceDuration - endsAt)
        guard lead >= 1 || tail >= 1 else { return nil }
        return "Starts \(clockText(lead)) into the recording \u{00B7} ends at \(clockText(endsAt))"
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
            let before = keep
            let wasDirty = metaDirty
            if !history.canUndo {
                chaptersFollowCuts = false
                decisions = EditDecisions(restored: Set(state.restored).union(Self.flaggedRestored(cuts)), added: state.added)
                chaptersFollowCuts = true
            }
            if !metaDirty, let meta = state.meta, meta.title != nil || meta.summary != nil {
                // Saved chapters already match the saved cuts.
                applyMeta(meta)
            } else if !before.isEmpty, before != keep {
                // The AI's chapters are on the AI's edit: move them onto the cuts made since.
                moveChapters(from: before)
                if !wasDirty { baseline = draft }
            }
            rawMeta = state.rawMeta
            rebuildDocument()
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
        let rows: [ChapterRow] = (meta?.chapters ?? []).map { ChapterRow(time: clockText($0.at), title: $0.title, exact: $0.at) }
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

    private func rebuildDocument() {
        let pauses: [Cut] = cuts.filter { $0.kind == "pause" }
        document = TranscriptDocument(words: bundle.transcript, pauses: pauses) { [names, bundle] label in
            guard let label, !label.isEmpty else { return nil }
            switch bundle.setup?.voices?[label] {
            case "left": return names.left
            case "right": return names.right
            default: return nil
            }
        }
    }

    func look(_ token: EditorToken) -> TokenLook {
        TokenLook(mark: cutIndex.mark(token))
    }

    /// The editor's actions for a selection.
    func actions(for r: ClosedRange<Int>, auth: AuthStore, makeReel: @escaping (Double, Double, String) -> Void) -> [EditorAction] {
        guard let span = document.timeRange(r) else { return [] }
        let marks: [TokenMark] = document.tokens[r].map { cutIndex.mark($0) }
        var out: [EditorAction] = []
        if marks.contains(where: { $0 != .cut }) {
            out.append(EditorAction(id: "cut", title: "Cut", icon: "scissors", tint: Color(red: 1, green: 0.45, blue: 0.45)) { [weak self] in
                guard let self else { return }
                self.apply(self.decisions.cutting(start: span.start, end: span.end, suggested: self.cuts), auth: auth)
            })
        }
        if marks.contains(.cut) {
            let green = Color(red: 0.45, green: 0.9, blue: 0.55)
            out.append(EditorAction(id: "restore", title: "Put back", icon: "arrow.uturn.backward.circle", tint: green) { [weak self] in
                guard let self else { return }
                self.apply(self.decisions.restoring(start: span.start, end: span.end, suggested: self.cuts), auth: auth)
            })
            // Inside a longer cut of the user's own (a cut chapter, a trimmed start or end): put back from
            // the selection to the end of that cut, or all of it. The AI's pause and filler trims inside stay.
            if let m = decisions.added.first(where: { $0.start < span.end && $0.end > span.start }) {
                let after: Double = m.end - span.end
                let before: Double = span.start - m.start
                if after > 0.5 {
                    out.append(EditorAction(id: "restoreFromHere", title: "Put back from here", icon: "arrow.uturn.forward.circle", tint: green) { [weak self] in
                        self?.putBack(selection: span, through: (max(span.start, m.start), m.end), auth: auth)
                    })
                }
                if after > 0.5 || before > 0.5 {
                    out.append(EditorAction(id: "restoreAll", title: "Put back all", icon: "arrow.uturn.backward.circle.fill", tint: green) { [weak self] in
                        self?.putBack(selection: span, through: (m.start, m.end), auth: auth)
                    })
                }
            }
        }
        out.append(EditorAction(id: "start", title: "Start here", icon: "arrow.right.to.line") { [weak self] in
            self?.trimStart(atSource: span.start, wordEnd: span.end, auth: auth)
        })
        out.append(EditorAction(id: "end", title: "End here", icon: "arrow.left.to.line") { [weak self] in
            self?.trimEnd(atSource: span.end, wordStart: span.start, auth: auth)
        })
        let length = span.end - span.start
        if length >= ClipTrim.minLength && length <= ClipTrim.maxLength {
            let title = String(document.plainText(r).prefix(60))
            out.append(EditorAction(id: "reel", title: "Make a Reel", icon: "sparkles.rectangle.stack", tint: Theme.highlight) {
                makeReel(span.start, span.end, title)
            })
        }
        out.append(EditorAction(id: "play", title: "Play", icon: "play.circle") { [weak self] in
            self?.playback.seek(source: span.start)
            self?.player.play()
        })
        return out
    }

    /// Makes a clip from a stretch of the transcript; it shows up on the Clips tab.
    func makeReel(start: Double, end: Double, title: String, auth: AuthStore) async -> Bool {
        if auth.blockedByReadOnly() { return false }
        do {
            _ = try await auth.makeClient().createClip(episodeId, start: start, end: end, title: title)
            auth.showNotice("Reel added to Clips", icon: "sparkles.rectangle.stack")
            return true
        } catch {
            auth.handle(error)
            auth.showNotice(friendlyMessage(for: error), icon: "exclamationmark.triangle.fill")
            return false
        }
    }

    /// Puts back the selected words (with any AI cut they touch) and the rest of `through` from the user's
    /// own cuts, as one change.
    private func putBack(selection span: (start: Double, end: Double), through range: (Double, Double), auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        let next = decisions
            .restoring(start: span.start, end: span.end, suggested: cuts)
            .restoringManual(start: range.0, end: range.1)
        let length: Double = max(0, EditMath.duration(next.keep(base: bundle.edit?.keep ?? [], suggested: cuts)) - editedDuration)
        // Shown first: a chapter label that comes back with this change replaces it with its own notice.
        auth.showNotice("Put back \(clockText(length))", icon: "arrow.uturn.backward.circle")
        apply(next, auth: auth)
    }

    /// Applies a change from the editor: recorded for undo, saved in the background.
    func apply(_ next: EditDecisions, auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        guard next != decisions else { return }
        history.record(decisions)
        decisions = next
        save(auth: auth)
    }

    func undo(auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        guard let prev = history.undo(from: decisions) else { return }
        decisions = prev
        save(auth: auth)
    }

    func redo(auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        guard let next = history.redo(from: decisions) else { return }
        decisions = next
        save(auth: auth)
    }

    /// Puts a cut back, or cuts it again (a tap on a pause).
    func toggle(cutId: String, auth: AuthStore) {
        apply(decisions.toggling(cutId), auth: auth)
    }

    /// Saves shortly after the last change; on failure the change stays on the phone and the next change retries.
    private func save(auth: AuthStore) {
        scheduleRebuild()
        if !chapterLabelsReturned.isEmpty {
            let names = chapterLabelsReturned
            chapterLabelsReturned = []
            saveMetaSoon(auth: auth)
            let what = names.count == 1 ? "Chapter \"\(names[0])\" is back" : "\(names.count) chapters are back"
            auth.showNotice(what, icon: "list.bullet.indent")
        }
        let snapshot = decisions
        patchTask?.cancel()
        patchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            do {
                try await auth.makeClient().patchDecisions(self.episodeId, snapshot)
                self.message = nil
            } catch is CancellationError {
                return
            } catch {
                auth.handle(error)
                self.message = "Couldn't save your last change. It's kept on this phone; check your connection."
            }
        }
    }

    // MARK: Meta

    func addChapter() {
        let last = chapters.last.flatMap { parseClockText($0.time) } ?? 0
        let next: Double = chapters.isEmpty ? 0 : last + 60
        chapters.append(ChapterRow(time: clockText(next), title: ""))
    }

    /// Removes the chapter's label only; the audio stays.
    func removeChapter(_ id: UUID) {
        chapters.removeAll { $0.id == id }
    }

    // MARK: Trimming (start, end, whole chapters)

    private func isKept(_ t: Double) -> Bool {
        keep.contains { $0[0] <= t && t < $0[1] }
    }

    /// Cuts everything in the recording before source time `t`: the episode starts there. When that word
    /// is itself cut (inside a cut chapter, say), it and the words after it up to the kept episode come back,
    /// so the episode really starts at it. `wordEnd` is the end of the selected words.
    func trimStart(atSource t: Double, wordEnd: Double? = nil, auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        let at: Double = max(0, t - 0.05)
        var next = at > 0.05 ? decisions.cutting(start: 0, end: at, suggested: cuts) : decisions
        if !isKept(t + 0.01) {
            if let wordEnd { next = next.restoring(start: at, end: wordEnd, suggested: cuts) }
            let resume: Double = keep.first(where: { $0[0] > t })?[0] ?? recordingEnd
            next = next.restoringManual(start: at, end: resume)
        }
        guard next != decisions else { return }
        apply(next, auth: auth)
        auth.showNotice("The episode now starts at that word", icon: "arrow.right.to.line")
    }

    /// Cuts everything in the recording after source time `t`: the episode ends there. When that word is
    /// itself cut, it and the words before it back to the kept episode come back. `wordStart` is the start
    /// of the selected words.
    func trimEnd(atSource t: Double, wordStart: Double? = nil, auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        let at: Double = t + 0.1
        var next = at < recordingEnd - 0.05 ? decisions.cutting(start: at, end: recordingEnd, suggested: cuts) : decisions
        if !isKept(t - 0.01) {
            if let wordStart { next = next.restoring(start: wordStart, end: at, suggested: cuts) }
            let from: Double = keep.last(where: { $0[1] < t })?[1] ?? 0
            next = next.restoringManual(start: from, end: at)
        }
        guard next != decisions else { return }
        apply(next, auth: auth)
        auth.showNotice("The episode now ends at that word", icon: "arrow.left.to.line")
    }

    /// Source range a chapter covers: from its time to the next chapter's (or the end of the recording).
    func chapterSpan(_ id: UUID) -> (start: Double, end: Double)? {
        guard let i = chapters.firstIndex(where: { $0.id == id }) else { return nil }
        return ChapterMath.span(chapters.map(\.seconds), index: i, keep: keep, recordingEnd: recordingEnd)
    }

    /// Cuts the chapter's whole stretch out of the episode (video, podcast audio and subtitles) and drops its label.
    func cutChapter(_ id: UUID, auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        guard let span = chapterSpan(id), let i = chapters.firstIndex(where: { $0.id == id }) else { return }
        let name = chapters[i].title
        let length: Double = EditMath.kept(span.start, span.end, keep: keep)
        let wasFirst = i == 0
        chapters.remove(at: i)
        apply(decisions.cutting(start: span.start, end: span.end, suggested: cuts), auth: auth)
        var removed = RemovedChapter(title: name, start: span.start, end: span.end)
        // The chapter after a cut first chapter becomes the first, at 0:00.
        if wasFirst, !chapters.isEmpty {
            removed.displaced = (chapters[0].id, span.end)
            chapters[0].time = clockText(0); chapters[0].exact = 0
        }
        removedChapters.append(removed)
        saveMetaSoon(auth: auth)
        auth.showNotice("Cut \"\(name)\" (\(clockText(length)))", icon: "scissors")
    }

    /// The episode starts at this chapter: everything before it is cut.
    func startAtChapter(_ id: UUID, auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        guard let span = chapterSpan(id), let i = chapters.firstIndex(where: { $0.id == id }) else { return }
        var removed: [RemovedChapter] = (0..<i).compactMap { j in
            chapterSpan(chapters[j].id).map { RemovedChapter(title: chapters[j].title, start: $0.start, end: $0.end) }
        }
        chapters.removeFirst(i)
        trimStart(atSource: span.start + 0.05, auth: auth)
        if !chapters.isEmpty {
            for k in removed.indices { removed[k].displaced = (chapters[0].id, span.start) }
            chapters[0].time = clockText(0); chapters[0].exact = 0
        }
        removedChapters += removed
        saveMetaSoon(auth: auth)
    }

    /// The episode ends where this chapter starts: it and everything after it are cut.
    func endBeforeChapter(_ id: UUID, auth: AuthStore) {
        if auth.blockedByReadOnly() { return }
        guard let span = chapterSpan(id), let i = chapters.firstIndex(where: { $0.id == id }), i > 0 else { return }
        let removed: [RemovedChapter] = (i..<chapters.count).compactMap { j in
            chapterSpan(chapters[j].id).map { RemovedChapter(title: chapters[j].title, start: $0.start, end: $0.end) }
        }
        chapters.removeSubrange(i...)
        apply(decisions.cutting(start: span.start, end: recordingEnd, suggested: cuts), auth: auth)
        removedChapters += removed
        auth.showNotice("The episode now ends before that chapter", icon: "arrow.left.to.line")
        saveMetaSoon(auth: auth)
    }

    /// Chapter times are edited-episode time: after a cut or a put-back they move with the words they sit on.
    private func moveChapters(from old: [[Double]]) {
        guard !chapters.isEmpty else { return }
        var rows = chapters
        let readable: [Int] = rows.indices.filter { rows[$0].seconds != nil }
        let moved: [Double] = ChapterMath.move(readable.map { rows[$0].seconds ?? 0 }, from: old, to: keep)
        for (k, i) in readable.enumerated() {
            rows[i].exact = moved[k]
            rows[i].time = clockText(moved[k])
        }
        chapters = rows
    }

    /// Brings back the label of a chapter taken out in this session once its stretch is kept again, at the
    /// first kept moment of that stretch (ChapterMath.returnTime).
    private func returnChapterLabels() {
        guard !removedChapters.isEmpty else { return }
        let keepNow = keep
        var rows = chapters
        var back: [String] = []
        removedChapters.removeAll { r in
            guard let at = ChapterMath.returnTime(start: r.start, end: r.end, keep: keepNow) else { return false }
            if let d = r.displaced, let k = rows.firstIndex(where: { $0.id == d.id }) {
                let own: Double = EditMath.sourceToEdited(d.at, keep: keepNow)
                rows[k].exact = own
                rows[k].time = clockText(own)
            }
            let already = rows.contains { $0.title == r.title && abs(($0.seconds ?? -10) - at) < 1.5 }
            if !already {
                rows.append(ChapterRow(time: clockText(at), title: r.title, exact: at))
                back.append(r.title)
            }
            return true
        }
        guard !back.isEmpty else {
            chapters = rows
            return
        }
        // Stable sort by time; rows without a readable time keep their place at the end.
        chapters = rows.enumerated().sorted { a, b in
            let x = a.element.seconds ?? .infinity, y = b.element.seconds ?? .infinity
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
        chapterLabelsReturned += back
    }

    /// Saves the chapters shortly after a chapter cut, so the description and podcast app chapters match the audio.
    private func saveMetaSoon(auth: AuthStore) {
        metaSaveTask?.cancel()
        metaSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.saveMeta(auth: auth)
        }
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
            Chapter(at: $0.seconds ?? 0, title: $0.title.trimmingCharacters(in: .whitespaces))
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

    /// What the full episode is doing, for the line on the Clips tab (task 28).
    var activity: FullEpisodeActivity {
        if exporting { return .exporting(percent: Int((exportProgress * 100).rounded())) }
        if podcastExporting { return .exportingAudio(percent: Int((podcastProgress * 100).rounded())) }
        if share != nil { return .readyToShare }
        guard assetId != nil, hasEdit else { return .ready }
        if videoError != nil, built == nil { return .failed }
        if !videoReady {
            switch opening {
            case .opening: return .opening
            case .downloading(let percent): return .downloading(percent: percent)
            case .stalled: return .stalled
            }
        }
        return built == nil ? .building : .ready
    }

    func loadVideo() async {
        guard let assetId, asset == nil else { return }
        let attempt = videoAttempt
        videoError = nil
        opening = .opening
        do {
            let (a, i) = try await OriginalVideo.open(localId: assetId) { [weak self] status in
                guard let self, self.videoAttempt == attempt, !self.videoReady else { return }
                self.opening = status
            }
            guard videoAttempt == attempt else { return }
            asset = a
            info = i
            videoReady = true
            scheduleRebuild()
        } catch {
            // Try again (or leaving the screen) cancels this attempt; the next one owns the state.
            if error is CancellationError || Task.isCancelled || videoAttempt != attempt { return }
            videoError = friendlyMessage(for: error)
        }
    }

    /// Try again: drops the current request and asks Photos afresh. Once the video is open,
    /// it rebuilds the preview instead.
    func retryVideo() {
        if videoReady {
            videoError = nil
            scheduleRebuild()
            return
        }
        AppLog.info(.media, "Try again on opening the original video")
        if let assetId { VideoLoader.restart(localId: assetId) }
        videoError = nil
        opening = .opening
        videoAttempt += 1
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
            // The same moment of the source, on the new edit's clock.
            let oldKeep = builtKeep.isEmpty ? keep : builtKeep
            let sourceAt: Double = position.isValid ? EditMath.editedToSource(position.seconds, keep: oldKeep) : 0
            builtKeep = keep
            built = result
            player.replaceCurrentItem(with: result.makePlayerItem())
            if position.isValid && position.seconds > 0 {
                let limit: Double = max(0, result.duration - 0.5)
                let target: Double = min(EditMath.sourceToEdited(sourceAt, keep: keep), limit)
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
            guard let at = row.seconds else { return nil }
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

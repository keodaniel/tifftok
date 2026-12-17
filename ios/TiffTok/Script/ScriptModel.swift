import SwiftUI
import TiffTokCore

/// One transcript paragraph and the tangent it sits inside (if any).
struct ScriptRow: Identifiable {
    let paragraph: ScriptParagraph
    let tangentId: String?
    let startsTangent: Bool
    var id: Int { paragraph.id }
}

@MainActor
final class ScriptModel: ObservableObject {
    @Published var info: ScriptInfo? { didSet { refreshMarks() } }
    /// The transcript laid out for the editor (task 24).
    @Published private(set) var document = TranscriptDocument(words: [])
    @Published private(set) var styleVersion = 0
    /// Undo for the editor: tangent decisions before each change.
    @Published private(set) var history = EditHistory<[String: String]>()
    private var cutIndex = CutIndex(cut: [], kept: [])
    @Published var rows: [ScriptRow] = []
    @Published var errorMessage: String?
    @Published var toast: String?
    @Published var busy = false
    @Published var transcriptMissing = false

    private var words: [Word]?
    private var pollTask: Task<Void, Never>?

    var script: ScriptDoc? { info?.script }
    var status: String { info?.status ?? "none" }
    var isWriting: Bool { status == "writing" }
    var canEdit: Bool { status == "proposed" }

    init(words: [Word]? = nil) {
        self.words = words
    }

    func load(id: String, auth: AuthStore) async {
        let api = auth.makeClient()
        do {
            info = try await api.script(id)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            auth.handle(error)
            errorMessage = friendlyMessage(for: error)
            return
        }
        if (status == "proposed" || status == "approved") && words == nil {
            do {
                if let fetched = try await api.transcript(id) {
                    words = fetched
                } else {
                    transcriptMissing = true
                }
            } catch is CancellationError {
                return
            } catch {
                auth.handle(error)
            }
        }
        rebuildRows()
        if isWriting { startPolling(id: id, auth: auth) }
    }

    /// While the AI is writing, check again every few seconds.
    private func startPolling(id: String, auth: AuthStore) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.load(id: id, auth: auth)
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func rebuildRows() {
        guard let words, let script else { rows = []; return }
        let paragraphs = ScriptText.paragraphs(from: words)
        var out: [ScriptRow] = []
        var lastTangent: String?
        for p in paragraphs {
            let t = ScriptText.tangent(for: p, in: script.tangents)
            let first = t != nil && t?.id != lastTangent
            out.append(ScriptRow(paragraph: p, tangentId: t?.id, startsTangent: first))
            lastTangent = t?.id
        }
        rows = out
        if document.isEmpty { document = TranscriptDocument(words: words) }
    }

    private func refreshMarks() {
        let tangents = script?.tangents ?? []
        cutIndex = CutIndex(cut: tangents.filter(\.isCut).map { [$0.start, $0.end] },
                            kept: tangents.filter { !$0.isCut }.map { [$0.start, $0.end] })
        styleVersion &+= 1
    }

    func look(_ token: EditorToken) -> TokenLook {
        TokenLook(mark: cutIndex.mark(token))
    }

    private var tangentDecisions: [String: String] {
        Dictionary(uniqueKeysWithValues: (script?.tangents ?? []).map { ($0.id, $0.decision) })
    }

    /// The editor's actions for a selection: cut or keep the AI's off-topic sections it touches, make a Reel.
    func actions(for r: ClosedRange<Int>, episodeId: String, auth: AuthStore) -> [EditorAction] {
        guard canEdit, let span = document.timeRange(r), let script else { return [] }
        let touched = script.tangents.filter { $0.start < span.end && $0.end > span.start }
        var out: [EditorAction] = []
        if touched.contains(where: { !$0.isCut }) {
            out.append(EditorAction(id: "cut", title: "Cut section", icon: "scissors", tint: Color(red: 1, green: 0.45, blue: 0.45)) { [weak self] in
                let change = Dictionary(uniqueKeysWithValues: touched.map { ($0.id, "cut") })
                Task { await self?.setTangents(change, episodeId: episodeId, auth: auth) }
            })
        }
        if touched.contains(where: { $0.isCut }) {
            out.append(EditorAction(id: "restore", title: "Keep section", icon: "arrow.uturn.backward.circle", tint: Color(red: 0.45, green: 0.9, blue: 0.55)) { [weak self] in
                let change = Dictionary(uniqueKeysWithValues: touched.map { ($0.id, "keep") })
                Task { await self?.setTangents(change, episodeId: episodeId, auth: auth) }
            })
        }
        let length = span.end - span.start
        if length >= ClipTrim.minLength && length <= ClipTrim.maxLength {
            let title = String(document.plainText(r).prefix(60))
            out.append(EditorAction(id: "reel", title: "Make a Reel", icon: "sparkles.rectangle.stack", tint: Theme.highlight) { [weak self] in
                Task { await self?.addReel(start: span.start, end: span.end, title: title, episodeId: episodeId, auth: auth) }
            })
        }
        return out
    }

    /// A note over the selection when it can't be cut: only the AI's sections are cut at this step.
    func selectionNote(for r: ClosedRange<Int>) -> String? {
        guard let span = document.timeRange(r) else { return nil }
        let n = document.words(in: r).count
        let words = n == 1 ? "1 word" : "\(n) words"
        let inside = (script?.tangents ?? []).contains { $0.start < span.end && $0.end > span.start }
        return inside ? "\(words) · \(spanText(span.end - span.start))"
                      : "\(words) · \(spanText(span.end - span.start)) · cut single words after approving"
    }

    /// Sets several tangent decisions at once (one save), recorded for undo unless it is an undo.
    func setTangents(_ change: [String: String], episodeId: String, auth: AuthStore, record: Bool = true) async {
        if auth.blockedByReadOnly() { return }
        guard canEdit, let current = info, var doc = current.script else { return }
        let before = tangentDecisions
        let real = change.filter { before[$0.key] != nil && before[$0.key] != $0.value }
        guard !real.isEmpty else { return }
        if record { history.record(before) }
        for (id, value) in real { doc = doc.setting(id, to: value) }
        var updated = current
        updated.script = doc
        info = updated
        do {
            let fields: [String: JSONValue] = real.mapValues { JSONValue.string($0) }
            _ = try await auth.makeClient().patchScript(episodeId, fields: ["decisions": .object(fields)])
        } catch {
            auth.handle(error)
            var reverted = updated
            var back = doc
            for id in real.keys { if let b = before[id] { back = back.setting(id, to: b) } }
            reverted.script = back
            info = reverted
            flash("Couldn't save that. \(friendlyMessage(for: error))")
        }
    }

    func undo(episodeId: String, auth: AuthStore) async {
        let now = tangentDecisions
        guard let prev = history.undo(from: now) else { return }
        await setTangents(prev, episodeId: episodeId, auth: auth, record: false)
    }

    func redo(episodeId: String, auth: AuthStore) async {
        let now = tangentDecisions
        guard let next = history.redo(from: now) else { return }
        await setTangents(next, episodeId: episodeId, auth: auth, record: false)
    }

    /// Adds a Reel the AI didn't pick; it is made when the script is approved.
    func addReel(start: Double, end: Double, title: String, episodeId: String, auth: AuthStore) async {
        if auth.blockedByReadOnly() { return }
        do {
            info = try await auth.makeClient().addScriptReel(episodeId, start: start, end: end, title: title)
            auth.showNotice("Reel added to the script", icon: "sparkles.rectangle.stack")
        } catch {
            auth.handle(error)
            flash("Couldn't add the Reel. \(friendlyMessage(for: error))")
        }
    }

    func tangent(_ id: String?) -> ScriptTangent? {
        guard let id else { return nil }
        return script?.tangents.first(where: { $0.id == id })
    }

    func flash(_ message: String) {
        toast = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.toast == message { self?.toast = nil }
        }
    }

    /// Flip a tangent between cut and keep, or a reel between make and skip. Updates the screen first.
    func toggle(_ itemId: String, episodeId: String, auth: AuthStore) async {
        if auth.blockedByReadOnly() { return }
        guard canEdit, let current = info, let doc = current.script, let before = doc.decision(of: itemId) else { return }
        let isTangent = doc.tangents.contains(where: { $0.id == itemId })
        let next: String
        if isTangent { next = before == "cut" ? "keep" : "cut" } else { next = before == "make" ? "skip" : "make" }
        var updated = current
        updated.script = doc.setting(itemId, to: next)
        info = updated
        do {
            let decisions: [String: JSONValue] = [itemId: .string(next)]
            _ = try await auth.makeClient().patchScript(episodeId, fields: ["decisions": .object(decisions)])
        } catch {
            auth.handle(error)
            var reverted = updated
            reverted.script = updated.script?.setting(itemId, to: before)
            info = reverted
            flash("Couldn't save that. \(friendlyMessage(for: error))")
        }
    }

    func pickTitle(_ title: String, episodeId: String, auth: AuthStore) async {
        if auth.blockedByReadOnly() { return }
        guard canEdit, let current = info, var doc = current.script, doc.title != title else { return }
        let old = doc.title
        doc.title = title
        var updated = current
        updated.script = doc
        info = updated
        do {
            _ = try await auth.makeClient().patchScript(episodeId, fields: ["title": .string(title)])
        } catch {
            auth.handle(error)
            var reverted = updated
            doc.title = old
            reverted.script = doc
            info = reverted
            flash("Couldn't save the title. \(friendlyMessage(for: error))")
        }
    }

    /// Sends feedback; the AI writes a new version. Returns true when it was accepted.
    func revise(_ feedback: String, episodeId: String, auth: AuthStore) async -> Bool {
        if auth.blockedByReadOnly() { return false }
        let text = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        busy = true
        defer { busy = false }
        do {
            try await auth.makeClient().reviseScript(episodeId, feedback: text)
            if var current = info {
                current.status = "writing"
                info = current
            }
            await load(id: episodeId, auth: auth)
            return true
        } catch {
            auth.handle(error)
            flash(friendlyMessage(for: error))
            return false
        }
    }

    func approve(episodeId: String, auth: AuthStore) async -> Bool {
        if auth.blockedByReadOnly() { return false }
        busy = true
        defer { busy = false }
        do {
            try await auth.makeClient().approveScript(episodeId)
            return true
        } catch {
            auth.handle(error)
            flash(friendlyMessage(for: error))
            return false
        }
    }

    var cutCount: Int { script?.tangents.filter { $0.isCut }.count ?? 0 }
    var makeCount: Int { script?.reels.filter { $0.isMake }.count ?? 0 }
}

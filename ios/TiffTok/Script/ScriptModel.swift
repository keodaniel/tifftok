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
    @Published var info: ScriptInfo?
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

import SwiftUI
import TiffTokCore

/// What kind of state an episode is in, for the screens that react to it.
enum EpisodeStateKind {
    case queued, processing, needsReview, failed, ready, other
}

/// The one place that turns the server's status and stage codes into words and colours.
struct StatusInfo {
    let label: String
    let color: Color
    let kind: EpisodeStateKind

    init(_ ep: EpisodeSummary) {
        self.init(status: ep.status, stage: ep.stage)
    }

    init(status: String, stage: String?) {
        switch status {
        // Two different asks, so two labels: the speaker check blocks the server early on, the
        // script review comes once the AI has written the script.
        case "waiting_setup":
            label = "Check speakers"; color = .yellow; kind = .needsReview
        case "waiting_review", "needs_review", "needs_tiff":
            label = "Review the script"; color = .yellow; kind = .needsReview
        case "queued", "uploading":
            label = "Queued"; color = Theme.highlight; kind = .queued
        case "failed", "error":
            label = "Failed"; color = .red; kind = .failed
        case "ready", "done", "complete", "completed":
            label = "Ready"; color = .green; kind = .ready
        case "processing":
            label = StatusInfo.shortStage(stage) ?? "Processing"; color = Theme.highlight; kind = .processing
        default:
            label = StatusInfo.readable(status); color = Theme.purple; kind = .other
        }
    }

    /// "waiting_review" -> "Waiting review".
    static func readable(_ code: String) -> String {
        let spaced = code.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        guard let first = spaced.first else { return "Processing" }
        return String(first).uppercased() + spaced.dropFirst().lowercased()
    }

    /// A stage as a short capitalised word for badges: "Transcribing".
    static func shortStage(_ stage: String?) -> String? {
        guard let stage, !stage.isEmpty else { return nil }
        switch stage {
        case "setup", "voices", "checking": return "Checking"
        case "downloading": return "Preparing"
        case "transcribing": return "Transcribing"
        case "selecting", "scripting": return "Finding moments"
        case "planning", "cutting", "writing": return "Editing"
        case "rendering", "clipping": return "Rendering"
        case "uploading": return "Finishing"
        default: return readable(stage)
        }
    }

    /// What the app is doing right now, in plain words, for the episode screen.
    static func stageSentence(_ stage: String?) -> String {
        guard let stage, !stage.isEmpty else { return "Getting started…" }
        switch stage {
        case "downloading": return "Getting your episode ready…"
        case "checking": return "Checking the recording…"
        case "setup": return "Finding the hosts…"
        case "voices": return "Learning who is talking…"
        case "transcribing": return "Transcribing…"
        case "selecting": return "Finding the best moments…"
        case "scripting": return "Writing the script…"
        case "planning": return "Planning the edit…"
        case "cutting": return "Cutting out the dead air…"
        case "writing": return "Writing the title and chapters…"
        case "rendering", "clipping": return "Making your clips…"
        case "uploading": return "Almost done…"
        default: return readable(stage) + "…"
        }
    }

    /// How long the current stage tends to take, for under the stage sentence. Until the script is
    /// written the server is transcribing and telling voices apart, which takes 1 to 2 hours on the
    /// home server for a one-hour episode (docs/ios-backlog.md, item 13).
    static func waitSentence(_ stage: String?) -> String {
        let leave = "You don't need to keep the app open. This screen updates on its own."
        switch stage ?? "" {
        case "", "downloading", "checking", "setup", "voices", "transcribing", "selecting", "scripting":
            return "This part usually takes 1 to 2 hours for a one-hour episode. " + leave
        default:
            return "This is the last part. " + leave
        }
    }

    /// What to tell the person when an episode failed. The server's own words only when they read well.
    static func failureMessage(_ raw: String?) -> String {
        let generic = "Something went wrong while making this episode. Try again, and if it keeps happening, delete it and upload it once more."
        guard let raw else { return generic }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if text.isEmpty || text.count > 140 || text.contains("\n") { return generic }
        if lower.contains("podclip") || lower.contains("traceback") || lower.contains("exit ") || lower.contains("exception") {
            return generic
        }
        return text
    }

    static func isActive(status: String) -> Bool {
        status == "queued" || status == "uploading" || status == "processing"
    }
}

/// A status badge that never wraps.
struct StatusBadge: View {
    let info: StatusInfo

    var body: some View {
        Pill(text: info.label, color: info.color)
    }
}

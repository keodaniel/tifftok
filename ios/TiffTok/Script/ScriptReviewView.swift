import SwiftUI
import TiffTokCore

/// Review the AI's proposed script: cut sections struck through in the transcript, Reels to make or skip,
/// title and chapters, then ask for changes or approve.
struct ScriptReviewView: View {
    let episodeId: String
    /// Transcript words from the edit bundle when the phone already has it; fetched otherwise.
    let bundleWords: [Word]?
    var onFinished: () -> Void = {}

    @EnvironmentObject var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ScriptModel
    @State private var showFeedback = false
    @State private var feedback = ""
    @State private var confirmApprove = false

    init(episodeId: String, bundleWords: [Word]?, onFinished: @escaping () -> Void = {}) {
        self.episodeId = episodeId
        self.bundleWords = bundleWords
        self.onFinished = onFinished
        _model = StateObject(wrappedValue: ScriptModel(words: bundleWords))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            content
            if let toast = model.toast {
                Text(toast)
                    .font(.footnote.weight(.semibold))
                    .padding(12)
                    .background(Theme.card, in: Capsule())
                    .padding(.bottom, 100)
                    .transition(.opacity)
            }
        }
        .navigationTitle("Review the script")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load(id: episodeId, auth: auth) }
        .onDisappear { model.stopPolling() }
        .measuresEditTime(.script, episodeId: episodeId)
        .sheet(isPresented: $showFeedback) { feedbackSheet }
        .confirmationDialog("Approve this script?", isPresented: $confirmApprove, titleVisibility: .visible) {
            Button("Approve") { Task { await approve() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(approveSummary)
        }
    }

    private var approveSummary: String {
        let reels = model.makeCount
        let cuts = model.cutCount
        let reelText = reels == 1 ? "1 Reel will be made" : "\(reels) Reels will be made"
        let cutText = cuts == 1 ? "1 section cut" : "\(cuts) sections cut"
        return "\(reelText) and \(cutText) from the full episode."
    }

    @ViewBuilder private var content: some View {
        if model.isWriting {
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text("The AI is revising…").font(.headline)
                Text("This takes a minute or two. You can leave this screen; you'll get an alert when it's ready.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let script = model.script, model.status == "proposed" || model.status == "approved" {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    titleSection(script)
                    reelsSection(script)
                    transcriptSection(script)
                    chaptersSection(script)
                    Color.clear.frame(height: 90)
                }
                .padding(16)
            }
            .overlay(alignment: .bottom) { actionBar }
        } else if let message = model.errorMessage {
            EmptyState(icon: "exclamationmark.triangle", title: "Couldn't load the script", message: message)
        } else if model.info != nil {
            EmptyState(icon: "text.badge.checkmark", title: "No script yet",
                       message: "The script shows up here when the AI has finished writing it.")
        } else {
            ProgressView("Loading the script…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Sections

    private func titleSection(_ script: ScriptDoc) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(script.title.isEmpty ? "Untitled" : script.title).font(.title3.bold())
            if let summary = script.summary, !summary.isEmpty {
                Text(summary).font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            if let warning = script.warning, !warning.isEmpty {
                Label(warning, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
            }
            if model.canEdit && !script.alternatives.isEmpty {
                Text("Other titles").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(script.alternatives, id: \.self) { alt in
                        Button {
                            Task { await model.pickTitle(alt, episodeId: episodeId, auth: auth) }
                        } label: {
                            Pill(text: alt, color: alt == script.title ? Theme.highlight : Theme.purple)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func reelsSection(_ script: ScriptDoc) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Reels (\(model.makeCount) of \(script.reels.count))").font(.headline)
            if script.reels.isEmpty {
                Text("The AI didn't propose any Reels.").font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            ForEach(script.reels) { reel in
                ScriptReelCard(reel: reel, enabled: true) {
                    Task { await model.toggle(reel.id, episodeId: episodeId, auth: auth) }
                }
            }
        }
    }

    private func transcriptSection(_ script: ScriptDoc) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Transcript").font(.headline)
            if model.canEdit && !script.tangents.isEmpty {
                Text("Struck-through sections will be cut. Tap one to keep it or cut it.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            if model.rows.isEmpty {
                Text(model.transcriptMissing ? "The transcript isn't available." : "Loading the transcript…")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
                ForEach(script.tangents) { t in
                    tangentLabel(t)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.rows) { row in
                        transcriptRow(row)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tangentLabel(_ t: ScriptTangent) -> some View {
        Button {
            Task { await model.toggle(t.id, episodeId: episodeId, auth: auth) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: t.isCut ? "scissors" : "checkmark.circle")
                Text("\(formatDuration(t.start)) \(t.topic)")
                    .strikethrough(t.isCut)
                Spacer(minLength: 0)
                Text(t.isCut ? "Cut" : "Keep").font(.caption.weight(.bold))
            }
            .font(.caption)
            .foregroundStyle(t.isCut ? Color.red.opacity(0.9) : Theme.highlight)
        }
        .buttonStyle(.plain)
        .disabled(!model.canEdit)
    }

    @ViewBuilder private func transcriptRow(_ row: ScriptRow) -> some View {
        let tangent = model.tangent(row.tangentId)
        let cut = tangent?.isCut ?? false
        VStack(alignment: .leading, spacing: 4) {
            if row.startsTangent, let tangent {
                tangentLabel(tangent)
                if !tangent.reason.isEmpty {
                    Text(tangent.reason).font(.caption2).foregroundStyle(Theme.secondaryText)
                }
            }
            HStack(alignment: .top, spacing: 8) {
                Text(formatDuration(row.paragraph.start))
                    .font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    .frame(width: 44, alignment: .leading)
                Text(row.paragraph.text)
                    .font(.subheadline)
                    .strikethrough(cut)
                    .foregroundStyle(cut ? Color.white.opacity(0.4) : Color.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if let tangent, model.canEdit {
                    Task { await model.toggle(tangent.id, episodeId: episodeId, auth: auth) }
                }
            }
        }
        .padding(.leading, tangent == nil ? 0 : 8)
        .overlay(alignment: .leading) {
            if tangent != nil {
                Rectangle().fill(cut ? Color.red.opacity(0.6) : Theme.highlight.opacity(0.6)).frame(width: 2)
            }
        }
    }

    private func chaptersSection(_ script: ScriptDoc) -> some View {
        Group {
            if !script.chapters.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Chapters").font(.headline)
                    ForEach(Array(script.chapters.enumerated()), id: \.offset) { _, c in
                        HStack {
                            Text(formatDuration(c.at)).font(.caption.monospacedDigit()).foregroundStyle(Theme.highlight)
                            Text(c.title).font(.subheadline)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
        }
    }

    // MARK: Actions

    private var actionBar: some View {
        HStack(spacing: 12) {
            if model.canEdit {
                Button { if !auth.blockedByReadOnly() { showFeedback = true } } label: {
                    Label("Ask for changes", systemImage: "text.bubble")
                        .font(.subheadline.weight(.semibold))
                        .padding(.vertical, 14).padding(.horizontal, 14)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("scriptFeedback")
                Button { if !auth.blockedByReadOnly() { confirmApprove = true } } label: {
                    if model.busy { ProgressView() } else { Label("Approve", systemImage: "checkmark.circle.fill") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.busy)
                .accessibilityIdentifier("scriptApprove")
            } else {
                Text("This script is approved.").font(.subheadline).foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial)
    }

    private var feedbackSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Tell the AI what to change, like \"cut the intro\" or \"find a funnier Reel\".")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
                TextEditor(text: $feedback)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(minHeight: 160)
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Ask for changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showFeedback = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { Task { await sendFeedback() } }
                        .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private func sendFeedback() async {
        let ok = await model.revise(feedback, episodeId: episodeId, auth: auth)
        if ok {
            feedback = ""
            showFeedback = false
            onFinished()
        }
    }

    private func approve() async {
        if await model.approve(episodeId: episodeId, auth: auth) {
            onFinished()
            dismiss()
        }
    }
}

struct ScriptReelCard: View {
    let reel: ScriptReel
    let enabled: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(reel.title.isEmpty ? "Untitled Reel" : reel.title)
                        .font(.subheadline.weight(.semibold))
                        .strikethrough(!reel.isMake)
                    if !reel.hook.isEmpty {
                        Text(reel.hook).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Text("\(formatDuration(reel.start)) to \(formatDuration(reel.end)), \(formatDuration(reel.duration))")
                        .font(.caption2).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 8)
                if let score = reel.score {
                    Text("\(Int(score))")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Theme.purple, in: Capsule())
                }
            }
            if let reason = reel.reason, !reason.isEmpty {
                Text(reason).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Picker("Decision", selection: Binding(get: { reel.isMake }, set: { _ in onToggle() })) {
                Text("Make").tag(true)
                Text("Skip").tag(false)
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .opacity(reel.isMake ? 1 : 0.6)
    }
}

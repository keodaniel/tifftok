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
    @State private var editing = false
    @StateObject private var noPlayback = EditorPlayback(player: nil)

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
        .fullScreenCover(isPresented: $editing) { editorScreen.environmentObject(auth) }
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
        VStack(alignment: .leading, spacing: 12) {
            Label("Transcript", systemImage: "text.alignleft").font(.headline)
            if script.tangents.isEmpty {
                Text("The AI didn't find anything off-topic to cut.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            } else {
                Text(script.tangents.count == 1 ? "The AI suggests cutting 1 off-topic section. Tap it to keep it."
                     : "The AI suggests cutting \(script.tangents.count) off-topic sections. Tap one to keep it.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                ForEach(script.tangents) { t in tangentLabel(t) }
            }
            Button { editing = true } label: {
                HStack {
                    Image(systemName: "text.cursor")
                    Text(model.canEdit ? "Read and edit the transcript" : "Read the transcript")
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(model.document.isEmpty)
            .opacity(model.document.isEmpty ? 0.5 : 1)
            .accessibilityIdentifier("openScriptEditor")
            if model.document.isEmpty {
                Text(model.transcriptMissing ? "The transcript isn't available." : "Loading the transcript…")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// The script's transcript in the shared editor: struck-through sections are cut, green ones kept.
    private var editorScreen: some View {
        NavigationStack {
            TranscriptEditor(
                document: model.document,
                styleVersion: model.styleVersion,
                look: { model.look($0) },
                actions: { model.actions(for: $0, episodeId: episodeId, auth: auth) },
                playback: noPlayback,
                undo: model.canEdit ? EditorUndo(
                    canUndo: model.history.canUndo, canRedo: model.history.canRedo,
                    undo: { Task { await model.undo(episodeId: episodeId, auth: auth) } },
                    redo: { Task { await model.redo(episodeId: episodeId, auth: auth) } }) : nil,
                onTapToken: { _ in },
                selectionNote: { model.selectionNote(for: $0) ?? "" })
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { editing = false }.accessibilityIdentifier("editorDone")
                }
            }
            .toolbarBackground(Theme.card, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .readOnlyToast()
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

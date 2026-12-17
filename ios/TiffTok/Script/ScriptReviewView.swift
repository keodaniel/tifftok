import AVKit
import SwiftUI
import TiffTokCore

/// Review the AI's proposed script: cut sections struck through in the transcript, Reels to make or skip,
/// title and chapters, then ask for changes or approve.
struct ScriptReviewView: View {
    let episodeId: String
    /// Transcript words from the edit bundle when the phone already has it; fetched otherwise.
    let bundleWords: [Word]?
    /// The original video in Photos, when it is on this phone; Script review plays stretches of it.
    let assetId: String?
    var onFinished: () -> Void = {}

    @EnvironmentObject var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ScriptModel
    @State private var showFeedback = false
    @State private var feedback = ""
    @State private var confirmApprove = false
    @State private var editing = false
    @StateObject private var noPlayback = EditorPlayback(player: nil)
    @StateObject private var preview: ScriptPreview

    init(episodeId: String, bundleWords: [Word]?, assetId: String? = nil, onFinished: @escaping () -> Void = {}) {
        self.episodeId = episodeId
        self.bundleWords = bundleWords
        self.assetId = assetId
        self.onFinished = onFinished
        _model = StateObject(wrappedValue: ScriptModel(words: bundleWords))
        _preview = StateObject(wrappedValue: ScriptPreview(assetId: assetId))
    }

    /// Restarts opening the original when something first asks for it, and on Try again.
    private var previewLoadKey: String { "\(preview.wanted)-\(preview.attempt)" }

    private func play(_ id: String, _ label: String, _ start: Double, _ end: Double) {
        preview.play(.init(id: id, label: label, start: start, end: end))
    }

    private func isPlaying(_ id: String) -> Bool {
        preview.current?.id == id && preview.isPlaying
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
        .task(id: previewLoadKey) { await preview.load() }
        .onDisappear {
            model.stopPolling()
            preview.stop()
        }
        .measuresEditTime(.script, episodeId: episodeId)
        .sheet(isPresented: $showFeedback) { feedbackSheet }
        .fullScreenCover(isPresented: $editing) { editorScreen.environmentObject(auth) }
        // A centered alert (a confirmation dialog pops out of the scroll view on iOS 26). It sits on a clear
        // background view so its light tint keeps the buttons readable without tinting the screen.
        .background {
            Color.clear
                .alert(approveTitle, isPresented: $confirmApprove) {
                    if model.script?.aiStepFailed == true {
                        Button("Try the AI again") { Task { await retryAI() } }
                        Button("Approve anyway") { Task { await approve() } }
                    } else {
                        Button("Approve") { Task { await approve() } }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(approveMessage)
                }
                .tint(Theme.alertTint)
        }
    }

    private var approveTitle: String {
        model.script?.aiStepFailed == true ? "The AI step didn't finish" : "Approve this script?"
    }

    private var approveMessage: String {
        if model.script?.aiStepFailed == true {
            return "There are no Reels and no off-topic sections to cut yet. Approving now makes the full episode with filler cuts only and no Reels."
        }
        return approveSummary
    }

    private func retryAI() async {
        if await model.revise("The last attempt didn't finish. Write the full script again.", episodeId: episodeId, auth: auth) {
            onFinished()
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
                    yourCallSection(script)
                    reelsSection(script)
                    transcriptSection(script)
                    chaptersSection(script)
                    Color.clear.frame(height: preview.current == nil ? 90 : 300)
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
            } else if preview.canPlay {
                Text("Tap play to hear a Reel from the original video.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            } else {
                Text("The original video isn't on this phone, so Reels can't be played here.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            ForEach(script.reels) { reel in
                ScriptReelCard(
                    reel: reel, enabled: true,
                    playing: isPlaying(reel.id),
                    onPlay: preview.canPlay ? {
                        play(reel.id, reel.title.isEmpty ? "Untitled Reel" : reel.title, reel.start, reel.end)
                    } : nil
                ) {
                    Task { await model.toggle(reel.id, episodeId: episodeId, auth: auth) }
                }
            }
        }
    }

    private func transcriptSection(_ script: ScriptDoc) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Transcript", systemImage: "text.alignleft").font(.headline)
            let sure = script.tangents.filter { !$0.ask }
            if script.tangents.isEmpty {
                Text("The AI didn't find anything off-topic to cut.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            } else if !sure.isEmpty {
                Text(sure.count == 1 ? "The AI suggests cutting 1 off-topic section. Tap it to keep it."
                     : "The AI suggests cutting \(sure.count) off-topic sections. Tap one to keep it.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                ForEach(sure) { t in tangentLabel(t) }
            }
            Button {
                preview.close()
                preview.prepare()
                editing = true
            } label: {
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
            VStack(spacing: 0) {
            editorVideo
            TranscriptEditor(
                document: model.document,
                styleVersion: model.styleVersion,
                look: { model.look($0) },
                actions: { model.actions(for: $0, episodeId: episodeId, auth: auth) },
                playback: preview.canPlay ? preview.playback : noPlayback,
                undo: model.canEdit ? EditorUndo(
                    canUndo: model.history.canUndo, canRedo: model.history.canRedo,
                    undo: { Task { await model.undo(episodeId: episodeId, auth: auth) } },
                    redo: { Task { await model.redo(episodeId: episodeId, auth: auth) } }) : nil,
                onTapToken: preview.canPlay ? nil : { _ in },
                // Without playback a tap has nothing else to do, so it selects; a cut word always selects.
                selectOnTap: { i in !preview.canPlay || model.look(model.document.tokens[i]).mark == .cut },
                selectionNote: { model.selectionNote(for: $0) ?? "" })
            }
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

    /// The original video over the transcript editor: a tap on a word plays from there.
    @ViewBuilder private var editorVideo: some View {
        if preview.canPlay {
            if let message = preview.errorMessage {
                HStack {
                    Text(message).font(.caption).foregroundStyle(.orange)
                    Spacer(minLength: 0)
                    Button("Try again") { preview.retry() }.font(.caption.weight(.semibold))
                }
                .padding(12)
                .background(Theme.card)
            } else if preview.ready {
                VideoPlayer(player: preview.player)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxHeight: 210)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
            } else {
                OpeningVideoView(status: preview.opening) { preview.retry() }
                    .frame(maxWidth: .infinity, minHeight: 150)
                    .background(Color.black)
            }
        }
    }

    /// Off-topic stretches in the middle that are the producer's call (task 26): side chat, inside jokes,
    /// private details, plugs and heated moments. Each asks "keep it?" with the AI's reason and two buttons.
    @ViewBuilder
    private func yourCallSection(_ script: ScriptDoc) -> some View {
        let calls = script.tangents.filter(\.ask)
        if !calls.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label("Your call", systemImage: "questionmark.bubble").font(.headline)
                Text(calls.count == 1 ? "This part may be off-topic. Keep it in the episode or cut it?"
                     : "These \(calls.count) parts may be off-topic. Keep each one in the episode or cut it?")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                ForEach(calls) { t in
                    callRow(t)
                    if t.id != calls.last?.id { Divider().overlay(Color.white.opacity(0.08)) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            .accessibilityIdentifier("scriptYourCall")
        }
    }

    private func callRow(_ t: ScriptTangent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(formatDuration(t.start)).font(.caption.monospacedDigit()).foregroundStyle(Theme.highlight)
                Text(t.label).font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text(formatDuration(t.end - t.start)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                if preview.canPlay {
                    ScriptPlayButton(playing: isPlaying(t.id)) { play(t.id, t.label, t.start, t.end) }
                        .accessibilityIdentifier("callPlay-\(t.id)")
                }
            }
            if let kind = t.flagText {
                Text(t.unsure ? "\(kind), the AI isn't sure" : kind).font(.caption.weight(.semibold)).foregroundStyle(.orange)
            }
            if !t.reason.isEmpty {
                Text(t.reason).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            HStack(spacing: 10) {
                choiceButton("Keep it", icon: "checkmark.circle", on: !t.isCut, tint: Theme.alertTint) {
                    if t.isCut { Task { await model.toggle(t.id, episodeId: episodeId, auth: auth) } }
                }
                .accessibilityIdentifier("callKeep-\(t.id)")
                choiceButton("Cut it", icon: "scissors", on: t.isCut, tint: .red) {
                    if !t.isCut { Task { await model.toggle(t.id, episodeId: episodeId, auth: auth) } }
                }
                .accessibilityIdentifier("callCut-\(t.id)")
            }
            .disabled(!model.canEdit)
        }
    }

    private func choiceButton(_ title: String, icon: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: on ? icon : "circle")
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .foregroundStyle(on ? Color.black : Color.white)
                .background(on ? tint : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tangentLabel(_ t: ScriptTangent) -> some View {
        HStack(spacing: 4) {
        if preview.canPlay {
            ScriptPlayButton(playing: isPlaying(t.id)) { play(t.id, t.label, t.start, t.end) }
                .accessibilityIdentifier("tangentPlay-\(t.id)")
        }
        Button {
            Task { await model.toggle(t.id, episodeId: episodeId, auth: auth) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: t.isCut ? "scissors" : "checkmark.circle")
                Text("\(formatDuration(t.start)) \(t.label)")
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
        VStack(alignment: .leading, spacing: 10) {
            ScriptMiniPlayer(preview: preview)
            if model.canEdit, model.script?.aiStepFailed == true {
                Label("The AI step didn't finish, so nothing is proposed yet. Tap Approve to try it again or go on without it.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .accessibilityIdentifier("scriptAIFailed")
            }
            actionButtons
        }
        .padding(16)
        .background(.ultraThinMaterial)
    }

    private var actionButtons: some View {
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
    var playing = false
    /// Plays the Reel's stretch of the original; nil when the original isn't on this phone.
    var onPlay: (() -> Void)?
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
                if let onPlay {
                    ScriptPlayButton(playing: playing, action: onPlay)
                        .accessibilityIdentifier("reelPlay-\(reel.id)")
                }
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

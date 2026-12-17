import AVKit
import SwiftUI
import TiffTokCore
import UIKit

struct FilesShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The full-episode tab for audio episodes: preview, totals, title and chapters, transcript with cuts, export.
struct FullEpisodeView: View {
    let episodeId: String
    let assetId: String?
    let bundle: EditBundle
    let showId: String?
    /// Called after "Make a Reel", so the Clips tab picks up the new clip.
    var onClipsChanged: () -> Void = {}

    @EnvironmentObject var auth: AuthStore
    @StateObject private var model: FullEpisodeModel
    @State private var copied = false
    @State private var editing = false

    init(episodeId: String, assetId: String?, bundle: EditBundle, showId: String?, names: HostNames,
         onClipsChanged: @escaping () -> Void = {}) {
        self.episodeId = episodeId
        self.assetId = assetId
        self.bundle = bundle
        self.showId = showId
        self.onClipsChanged = onClipsChanged
        _model = StateObject(wrappedValue: FullEpisodeModel(
            episodeId: episodeId, assetId: assetId, bundle: bundle, names: names))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !model.hasEdit {
                EmptyState(icon: "text.alignleft", title: "Full episode isn't ready",
                           message: "The transcript, title and chapters appear here once processing finishes.")
            } else {
                totals
                preview
                transcriptCard
                exportBlock
                metaCard
                chaptersCard
            }
            if let message = model.message {
                Text(message).font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
        .task { await model.load(auth: auth) }
        .task(id: model.videoAttempt) { await model.loadVideo() }
        .sheet(item: $model.share, onDismiss: { model.shareClosed() }) { item in
            FilesShareSheet(urls: item.urls).presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $model.askCapcut) {
            CapcutQuestionSheet { minutes in
                Task { await model.answerCapcut(minutes: minutes, auth: auth) }
            }
        }
        .measuresEditTime(.fullEpisode, episodeId: episodeId)
        .fullScreenCover(isPresented: $editing) {
            FullEpisodeEditorScreen(model: model, hasVideo: assetId != nil) { start, end, title in
                Task {
                    if await model.makeReel(start: start, end: end, title: title, auth: auth) { onClipsChanged() }
                }
            }
            .environmentObject(auth)
        }
    }

    // MARK: Pieces

    private var totals: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "scissors").foregroundStyle(Theme.highlight)
                Text(model.totalsLine).font(.headline.monospacedDigit())
                Spacer(minLength: 0)
            }
            if let trim = model.trimLine {
                Text(trim)
                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("episodeTrimLine")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    @ViewBuilder private var preview: some View {
        if assetId == nil {
            EmptyState(icon: "iphone.slash", title: "The original video isn't on this phone",
                       message: "The preview and export use the video you picked when you uploaded this episode. You can still read and edit the transcript, title and chapters here.")
        } else if let error = model.videoError, model.built == nil {
            VStack(spacing: 0) {
                EmptyState(icon: "video.slash",
                           title: model.videoReady ? "Can't build the preview" : "Can't open the original video",
                           message: error)
                Button("Try again") { model.retryVideo() }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("videoRetry")
            }
        } else if !model.videoReady {
            // A minimum height, not 16:9, so the stalled message and Try again always fit.
            OpeningVideoView(status: model.opening) { model.retryVideo() }
                .frame(maxWidth: .infinity, minHeight: 200)
                .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if model.built == nil {
            VStack(spacing: 8) {
                ProgressView()
                Text("Building the preview")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            VideoPlayer(player: model.player)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if model.building { ProgressView().padding(8) }
                }
        }
    }

    private var podcastArtist: String {
        auth.show(id: showId)?.name ?? AppInfo.name
    }

    private var podcastTarget: Double {
        auth.show(id: showId)?.loudnessTarget ?? LoudnessMath.podcastDefaultLufs
    }

    @ViewBuilder private var exportBlock: some View {
        if model.canExportPodcast || model.built != nil {
            VStack(alignment: .leading, spacing: 10) {
                if model.canExportPodcast {
                    Button {
                        model.startPodcastExport(auth: auth, artist: podcastArtist, targetLufs: podcastTarget)
                    } label: {
                        Label(model.podcastExporting ? "Exporting audio" : "Export for podcast apps",
                              systemImage: "waveform")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.podcastExporting || model.exporting)
                    .accessibilityIdentifier("exportPodcast")
                    if model.podcastExporting {
                        ProgressView(value: model.podcastProgress).tint(Theme.highlight)
                        HStack {
                            Text("Exporting \(Int(model.podcastProgress * 100))%")
                                .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                                .accessibilityIdentifier("exportPodcastProgress")
                            Spacer(minLength: 0)
                            Button("Cancel") { model.cancelPodcast() }
                                .font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("exportPodcastCancel")
                        }
                    } else if model.lastPodcast != nil {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text("Audio exported. The show notes are on your clipboard.")
                                .font(.footnote)
                            Spacer(minLength: 0)
                            Button("Share again") { model.sharePodcastAgain() }
                                .font(.footnote.weight(.semibold))
                                .accessibilityIdentifier("exportPodcastShareAgain")
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("exportPodcastDone")
                    } else {
                        Text("Audio only (.m4a) with your chapters, title and loudness set for podcast apps. The show notes are copied too.")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
                if model.built != nil {
                    Button {
                        Task { await model.export(auth: auth) }
                    } label: {
                        Label(model.exporting ? "Exporting" : "Export 1080p video, subtitles and description",
                              systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.exporting || model.building || model.podcastExporting)
                    .accessibilityIdentifier("exportEpisode")
                    if model.exporting {
                        ProgressView(value: model.exportProgress)
                        Text("Keep the app open while it renders.")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
    }

    private var metaCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Title").font(.subheadline.weight(.semibold))
            TextField("Episode title", text: $model.title, axis: .vertical)
                .textFieldStyle(.roundedBorder)
            let choices: [String] = model.alternatives.filter { $0 != model.title }
            if !choices.isEmpty {
                Text("Other titles").font(.caption).foregroundStyle(Theme.secondaryText)
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(choices, id: \.self) { alt in
                        Button { model.pickTitle(alt) } label: {
                            Text(alt).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Theme.purple.opacity(0.28), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Text("Summary").font(.subheadline.weight(.semibold)).padding(.top, 4)
            TextEditor(text: $model.summary)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var chaptersCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chapters").font(.subheadline.weight(.semibold))
            Text("Chapters label the topics for podcast apps and the description. To take one out of the episode, or to start or end the episode at one, tap \u{2026} next to it.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            ForEach($model.chapters) { $row in
                HStack(spacing: 8) {
                    Button {
                        if let at = parseClockText(row.time) { model.seek(editedSeconds: at) }
                    } label: {
                        Image(systemName: "play.circle").foregroundStyle(Theme.highlight)
                    }
                    .buttonStyle(.plain)
                    TextField("0:00", text: $row.time)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numbersAndPunctuation)
                        .frame(width: 76)
                    TextField("Chapter title", text: $row.title)
                        .textFieldStyle(.roundedBorder)
                    chapterMenu(row)
                }
            }
            HStack {
                Button { model.addChapter() } label: { Label("Add chapter", systemImage: "plus") }
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = model.descriptionText
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy description", systemImage: "doc.on.doc")
                }
            }
            .font(.subheadline)
            if let problem = model.metaProblem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            Button {
                Task { await model.saveMeta(auth: auth) }
            } label: {
                Text(model.savingMeta ? "Saving" : "Save title, summary and chapters")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!model.metaDirty || model.metaProblem != nil || model.savingMeta)
            .opacity(model.metaDirty ? 1 : 0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// What a chapter can do: cut its stretch, start or end the episode at it, or drop just the label.
    private func chapterMenu(_ row: ChapterRow) -> some View {
        let isFirst = model.chapters.first?.id == row.id
        let n: Int = (model.chapters.firstIndex(where: { $0.id == row.id }) ?? 0) + 1
        return Menu {
            Button(role: .destructive) { model.cutChapter(row.id, auth: auth) } label: {
                Label("Cut this chapter from the episode", systemImage: "scissors")
            }
            .accessibilityIdentifier("chapterCut-\(n)")
            if !isFirst {
                Button { model.startAtChapter(row.id, auth: auth) } label: {
                    Label("Start the episode here", systemImage: "arrow.right.to.line")
                }
                .accessibilityIdentifier("chapterStart-\(n)")
                Button { model.endBeforeChapter(row.id, auth: auth) } label: {
                    Label("End the episode before this", systemImage: "arrow.left.to.line")
                }
                .accessibilityIdentifier("chapterEnd-\(n)")
            }
            Button { model.removeChapter(row.id) } label: {
                Label("Remove the label only (keeps the audio)", systemImage: "tag.slash")
            }
            .accessibilityIdentifier("chapterRemoveLabel-\(n)")
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 32, height: 32)
        }
        .accessibilityLabel("Chapter options")
        .accessibilityIdentifier("chapterMenu-\(n)")
    }

    /// The way into the editor: the first lines of the transcript and one big button.
    private var transcriptCard: some View {
        Button { editing = true } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Transcript", systemImage: "text.alignleft").font(.headline)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Theme.secondaryText)
                }
                Text(previewText)
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.82))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Text("Edit it like a document: select words to cut them or put cuts back, tap Start here or End here to trim the episode's ends, or make a Reel.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                HStack {
                    Image(systemName: "pencil.line")
                    Text("Edit transcript")
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("openTranscriptEditor")
    }

    private var previewText: String {
        let words = model.document.tokens.prefix(60).filter { $0.kind == .word }.map(\.text)
        return words.isEmpty ? "The transcript appears here once it's ready." : words.joined(separator: " ")
    }
}

/// The full episode's transcript editor, full screen: the preview on top, the totals, the text.
struct FullEpisodeEditorScreen: View {
    @ObservedObject var model: FullEpisodeModel
    let hasVideo: Bool
    let makeReel: (Double, Double, String) -> Void

    @EnvironmentObject var auth: AuthStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if hasVideo, model.built != nil {
                    VideoPlayer(player: model.player)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .frame(maxHeight: 210)
                        .frame(maxWidth: .infinity)
                        .background(Color.black)
                }
                HStack(spacing: 8) {
                    Image(systemName: "scissors").foregroundStyle(Theme.highlight)
                    Text(model.totalsLine)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .accessibilityIdentifier("editorTotals")
                    Spacer(minLength: 0)
                    if model.building { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.card)
                if let message = model.message {
                    Text(message)
                        .font(.caption).foregroundStyle(.orange)
                        .padding(.horizontal, 16).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                TranscriptEditor(
                    document: model.document,
                    styleVersion: model.styleVersion,
                    look: { model.look($0) },
                    actions: { model.actions(for: $0, auth: auth, makeReel: makeReel) },
                    playback: model.playback,
                    undo: EditorUndo(
                        canUndo: model.history.canUndo, canRedo: model.history.canRedo,
                        undo: { model.undo(auth: auth) }, redo: { model.redo(auth: auth) }),
                    onTapToken: { i in
                        let t = model.document.tokens[i]
                        // A tap on a pause cuts it or puts it back; a tap on a word jumps there.
                        if let id = t.cutId { model.toggle(cutId: id, auth: auth) } else { model.playback.seek(source: t.start) }
                    },
                    // A tap on a struck-through word selects it, so Put back is one tap away
                    // (playing from a cut word would only start at the next kept one).
                    selectOnTap: { i in
                        let t = model.document.tokens[i]
                        return t.kind == .word && t.cutId == nil && model.look(t).mark == .cut
                    })
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("editorDone")
                }
            }
            .toolbarBackground(Theme.card, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        // Edit time keeps counting on the Full episode tab underneath, which stays on screen.
        .readOnlyToast()
    }
}

/// One question, once per episode: how long would this have taken before? Skip is always fine.
struct CapcutQuestionSheet: View {
    let onAnswer: (Int?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var minutes: Int? {
        guard let n = Int(text.trimmingCharacters(in: .whitespaces)), n >= 1, n <= 1440 else { return nil }
        return n
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("How long would this episode have taken you before?")
                .font(.title3.bold())
                .accessibilityIdentifier("capcutQuestion")
            Text("A rough guess in minutes is fine. It helps show how much time \(AppInfo.name) saves you.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText)
            HStack(spacing: 10) {
                TextField("90", text: $text)
                    .keyboardType(.numberPad)
                    .focused($focused)
                    .font(.title2.monospacedDigit())
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: 140)
                    .accessibilityIdentifier("capcutMinutes")
                Text("minutes").foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 0)
            }
            Button { onAnswer(minutes) } label: { Text("Save") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(minutes == nil)
                .opacity(minutes == nil ? 0.5 : 1)
                .accessibilityIdentifier("capcutSave")
            Button("Skip") { onAnswer(nil) }
                .frame(maxWidth: .infinity)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityIdentifier("capcutSkip")
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(Theme.background.ignoresSafeArea())
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(false)
    }
}

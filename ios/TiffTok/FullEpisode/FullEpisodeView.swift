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

    @EnvironmentObject var auth: AuthStore
    @StateObject private var model: FullEpisodeModel
    @State private var copied = false

    init(episodeId: String, assetId: String?, bundle: EditBundle, showId: String?, names: HostNames) {
        self.episodeId = episodeId
        self.assetId = assetId
        self.bundle = bundle
        self.showId = showId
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
                exportBlock
                metaCard
                chaptersCard
                transcript
            }
            if let message = model.message {
                Text(message).font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
        .task { await model.load(auth: auth) }
        .task { await model.loadVideo() }
        .sheet(item: $model.share) { item in
            FilesShareSheet(urls: item.urls).presentationDetents([.medium, .large])
        }
    }

    // MARK: Pieces

    private var totals: some View {
        HStack {
            Image(systemName: "scissors").foregroundStyle(Theme.highlight)
            Text(model.totalsLine).font(.headline.monospacedDigit())
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    @ViewBuilder private var preview: some View {
        if assetId == nil {
            EmptyState(icon: "iphone.slash", title: "The original video isn't on this phone",
                       message: "The preview and export use the video you picked when you uploaded this episode. You can still read and edit the transcript, title and chapters here.")
        } else if let error = model.videoError, model.built == nil {
            EmptyState(icon: "video.slash", title: "Can't open the original video", message: error)
        } else if !model.videoReady || model.built == nil {
            VStack(spacing: 8) {
                ProgressView()
                Text(model.videoReady ? "Building the preview" : "Opening the original video")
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

    @ViewBuilder private var exportBlock: some View {
        if model.built != nil {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    Task { await model.export() }
                } label: {
                    Label(model.exporting ? "Exporting" : "Export 1080p video, subtitles and description",
                          systemImage: "square.and.arrow.up")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.exporting || model.building)
                .accessibilityIdentifier("exportEpisode")
                if model.exporting {
                    ProgressView(value: model.exportProgress)
                    Text("Keep the app open while it renders.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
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
                    Button { model.removeChapter(row.id) } label: {
                        Image(systemName: "minus.circle").foregroundStyle(Theme.secondaryText)
                    }
                    .buttonStyle(.plain)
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

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Transcript").font(.subheadline.weight(.semibold))
            Text("Struck-through words are cut. Tap one to put it back; tap a word to jump there in the preview.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(model.paragraphs) { p in
                    ParagraphView(paragraph: p, model: model)
                }
            }
        }
    }
}

private struct ParagraphView: View {
    let paragraph: TranscriptParagraph
    @ObservedObject var model: FullEpisodeModel
    @EnvironmentObject var auth: AuthStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let name = model.speakerName(paragraph.speaker) {
                    Text(name).font(.caption.weight(.bold)).foregroundStyle(Theme.highlight)
                }
                Text(clockText(EditMath.sourceToEdited(paragraph.start, keep: model.keep)))
                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
            }
            FlowLayout(spacing: 4, lineSpacing: 6) {
                ForEach(Array(paragraph.items.enumerated()), id: \.offset) { _, item in
                    itemView(item)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func itemView(_ item: TranscriptItem) -> some View {
        switch item {
        case .word(let w):
            if let cutId = w.cutId {
                let active: Bool = model.isCutActive(cutId)
                Button { model.toggle(cutId: cutId, auth: auth) } label: {
                    Text(w.text)
                        .font(.system(size: 16))
                        .strikethrough(active)
                        .foregroundStyle(active ? Color.white.opacity(0.35) : Color.white)
                        .padding(.horizontal, 3)
                        .background(active ? Color.red.opacity(0.14) : Color.green.opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                Text(w.text)
                    .font(.system(size: 16))
                    .onTapGesture { model.seek(sourceSeconds: w.start) }
            }
        case .pause(let cut):
            let active: Bool = model.isCutActive(cut.id)
            let label: String = String(format: "\u{23F8} %.1f s", cut.end - cut.start)
            Button { model.toggle(cutId: cut.id, auth: auth) } label: {
                Text(label)
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(active ? Theme.purple.opacity(0.35) : Color.green.opacity(0.25), in: Capsule())
                    .opacity(active ? 1 : 0.8)
            }
            .buttonStyle(.plain)
        }
    }
}

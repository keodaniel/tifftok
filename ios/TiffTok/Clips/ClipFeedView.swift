import SwiftUI
import TiffTokCore
import UIKit

private struct EditTarget: Identifiable {
    let id: String
}

/// Vertical paging feed of live-preview cards for an audio episode. Fills the space it is given.
struct ClipFeedView: View {
    let episodeId: String
    let assetId: String
    let bundle: EditBundle
    let serverClips: [Clip]
    let style: CaptionStyle

    @EnvironmentObject var auth: AuthStore
    @StateObject private var model: ClipFeedModel
    @State private var activeId: String?
    @State private var muted = true
    @State private var editing: EditTarget?

    init(episodeId: String, assetId: String, bundle: EditBundle, serverClips: [Clip],
         style: CaptionStyle = .standard) {
        self.style = style
        self.episodeId = episodeId
        self.assetId = assetId
        self.bundle = bundle
        self.serverClips = serverClips
        _model = StateObject(wrappedValue: ClipFeedModel(
            episodeId: episodeId, assetId: assetId, bundle: bundle, serverClips: serverClips, style: style))
    }

    var body: some View {
        Group {
            switch model.video {
            case .loading:
                ProgressView("Opening the original video").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable(let message):
                EmptyState(icon: "video.slash", title: "Can't open the original video", message: message)
                    .frame(maxHeight: .infinity)
            case .ready:
                feed
            }
        }
        .task { await model.loadVideo() }
        .measuresEditTime(.clips, episodeId: episodeId)
        .onChange(of: serverClips) { _ in model.update(bundle: bundle, serverClips: serverClips) }
        .sheet(item: $editing) { target in
            ClipEditorView(model: model, clipId: target.id).environmentObject(auth)
        }
        .sheet(item: $model.share) { item in
            ShareSheet(url: item.url).presentationDetents([.medium, .large])
        }
        .alert(AppInfo.name, isPresented: Binding(
            get: { model.message != nil }, set: { if !$0 { model.message = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
    }

    private var feed: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(model.clips) { clip in
                    ClipCardView(
                        clip: clip, built: model.previews[clip.id],
                        poster: model.posters[clip.id],
                        previewFailed: model.failedPreviews.contains(clip.id),
                        onRetryPreview: { model.retryPreview(clip.id) },
                        isActive: (activeId ?? model.clips.first?.id) == clip.id,
                        muted: $muted,
                        exporting: model.exportingId == clip.id,
                        exportProgress: model.exportProgress,
                        onDecision: { d in Task { await model.decide(clip.id, d, auth: auth) } },
                        onEdit: { editing = EditTarget(id: clip.id) },
                        onExport: { Task { await model.export(clip.id) } }
                    )
                    .containerRelativeFrame(.vertical)
                    .id(clip.id)
                    .task { await model.ensurePreview(clip.id) }
                    .onDisappear { model.dropPreview(clip.id) }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $activeId)
    }
}

struct ClipCardView: View {
    let clip: ClipState
    let built: BuiltClip?
    var poster: UIImage?
    var previewFailed: Bool = false
    var onRetryPreview: () -> Void = {}
    let isActive: Bool
    @Binding var muted: Bool
    let exporting: Bool
    let exportProgress: Double
    let onDecision: (String?) -> Void
    let onEdit: () -> Void
    let onExport: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            player
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            info
        }
        .padding(.vertical, 8)
    }

    private var player: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card)
            if let built {
                ClipPlayerView(built: built, isPlaying: isActive, isMuted: muted)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onTapGesture { muted.toggle() }
            } else {
                placeholder
            }
            HStack(spacing: 8) {
                if let score = clip.score {
                    Text("\(Int(score))")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Theme.purple, in: Capsule())
                }
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.caption)
                    .padding(6)
                    .background(Color.black.opacity(0.45), in: Circle())
            }
            .padding(10)
            .allowsHitTesting(false)
        }
        .aspectRatio(9.0 / 16.0, contentMode: .fit)
        .overlay(alignment: .bottom) {
            if exporting {
                VStack(spacing: 6) {
                    ProgressView(value: exportProgress)
                    Text("Exporting \(Int(exportProgress * 100))%").font(.caption)
                }
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(16)
            }
        }
    }

    /// A still frame (when there is one) with a spinner, or a retry when the preview failed.
    private var placeholder: some View {
        ZStack {
            if let poster {
                Image(uiImage: poster)
                    .resizable()
                    .scaledToFill()
                    .overlay(Color.black.opacity(0.35))
            }
            if previewFailed {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Couldn't build this preview").font(.footnote)
                    Button("Try again", action: onRetryPreview)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("clipPreviewRetry")
                }
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Building preview").font(.caption).foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var info: some View {
        VStack(spacing: 10) {
            VStack(spacing: 2) {
                Text(clip.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                Text(formatDuration(clip.duration)).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            HStack(spacing: 8) {
                decisionButton(title: "Skip", icon: "xmark", value: "rejected")
                decisionButton(title: "Keep", icon: "checkmark", value: "approved")
                Button(action: onEdit) {
                    Label("Edit", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("clipEdit")
                Button(action: onExport) {
                    Label("Export", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.purple)
                .disabled(exporting)
                .accessibilityIdentifier("clipExport")
            }
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
    }

    private func decisionButton(title: String, icon: String, value: String) -> some View {
        let selected = clip.decision == value
        return Button { onDecision(selected ? nil : value) } label: {
            Label(title, systemImage: icon).labelStyle(.iconOnly).frame(minWidth: 28)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(title)
        .tint(selected ? (value == "approved" ? Color.green : Color.red) : Color.white)
        .accessibilityIdentifier(value == "approved" ? "clipKeep" : "clipSkip")
    }
}

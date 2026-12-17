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
    @State private var posting: EditTarget?
    @AppStorage(ReelsOverlaySetting.key) private var showOverlay = false

    init(episodeId: String, assetId: String, bundle: EditBundle, serverClips: [Clip],
         style: CaptionStyle = .standard, showName: String = "") {
        self.style = style
        self.episodeId = episodeId
        self.assetId = assetId
        self.bundle = bundle
        self.serverClips = serverClips
        _model = StateObject(wrappedValue: ClipFeedModel(
            episodeId: episodeId, assetId: assetId, bundle: bundle, serverClips: serverClips, style: style,
            showName: showName))
    }

    var body: some View {
        Group {
            switch model.video {
            case .loading(let status):
                OpeningVideoView(status: status) { model.retryVideo() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable(let message):
                VStack(spacing: 0) {
                    EmptyState(icon: "video.slash", title: "Can't open the original video", message: message)
                    Button("Try again") { model.retryVideo() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("videoRetry")
                }
                .frame(maxHeight: .infinity)
            case .ready:
                VStack(spacing: 0) {
                    ReelsSaveBar(model: model)
                    feed
                }
            }
        }
        .task(id: model.videoAttempt) { await model.loadVideo() }
        .measuresEditTime(.clips, episodeId: episodeId)
        .onChange(of: serverClips) { _ in model.update(bundle: bundle, serverClips: serverClips) }
        .sheet(item: $editing) { target in
            ClipEditorView(model: model, clipId: target.id).environmentObject(auth)
        }
        .sheet(item: $posting) { target in
            PostSheet(model: model, clipId: target.id).environmentObject(auth)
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

    /// The editor, the post sheet or the share sheet is up over the feed.
    private var sheetOpen: Bool { editing != nil || posting != nil || model.share != nil }

    private var feed: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(model.clips) { clip in
                    ClipCardView(
                        clip: clip, built: model.previews[clip.id],
                        poster: model.posters[clip.id],
                        previewFailed: model.failedPreviews.contains(clip.id),
                        onRetryPreview: { model.retryPreview(clip.id) },
                        // A card plays only while nothing covers the feed: with the editor or the
                        // post sheet open, the card underneath waits paused (and silent).
                        isActive: !sheetOpen && (activeId ?? model.clips.first?.id) == clip.id,
                        muted: $muted,
                        showOverlay: $showOverlay,
                        saving: model.queue.currentId == clip.id,
                        saveProgress: model.queue.progress,
                        saved: clip.isKept && model.isSaved(clip.id),
                        onDecision: { d in Task { await model.decide(clip.id, d, auth: auth) } },
                        onEdit: { editing = EditTarget(id: clip.id) },
                        onPost: { posting = EditTarget(id: clip.id) }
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
    @Binding var showOverlay: Bool
    /// This Reel is being saved to Photos right now.
    let saving: Bool
    let saveProgress: Double
    /// Its latest version is in Photos.
    let saved: Bool
    let onDecision: (String?) -> Void
    let onEdit: () -> Void
    let onPost: () -> Void

    @StateObject private var preview = ClipPreview()

    var body: some View {
        VStack(spacing: 10) {
            player
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            info
        }
        .padding(.vertical, 8)
        .onChange(of: built?.id, initial: true) { _, _ in showBuilt() }
        .onChange(of: isActive) { _, active in if active { preview.autoplay() } else { preview.pause() } }
        .onAppear { showBuilt() }
        .onDisappear { preview.stop() }
    }

    /// The card's preview plays while it is the card on screen; it loops until paused.
    private func showBuilt() {
        if let built { preview.load(built, play: isActive) } else { preview.stop() }
    }

    private var player: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card)
            if built != nil {
                ClipPlayerView(preview: preview)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onTapGesture { preview.toggle() }
                    .accessibilityIdentifier("clipPreview")
                if showOverlay {
                    ReelsOverlay().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            } else {
                placeholder
            }
            if built != nil {
                ReelsOverlayToggle(isOn: $showOverlay)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            HStack(spacing: 8) {
                if let score = clip.score {
                    Text("\(Int(score))")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Theme.purple, in: Capsule())
                }
            }
            .padding(10)
            .allowsHitTesting(false)
        }
        .aspectRatio(9.0 / 16.0, contentMode: .fit)
        .overlay(alignment: .bottom) {
            if built != nil, !saving {
                ClipPreviewControls(preview: preview, muted: $muted)
                    .padding(10)
            }
        }
        .overlay(alignment: .bottom) {
            if saving {
                VStack(spacing: 6) {
                    ProgressView(value: saveProgress)
                    Text("Saving to Photos \(Int(saveProgress * 100))%").font(.caption)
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
            VStack(spacing: 4) {
                Text(clip.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    Text(formatDuration(clip.duration)).font(.caption).foregroundStyle(Theme.secondaryText)
                    if let posted = clip.postedAt {
                        Pill(text: "Posted \(PostSheet.shortDate(posted))", color: .green)
                            .accessibilityIdentifier("clipPostedBadge")
                    } else if saved {
                        Pill(text: "In Photos", color: Theme.purple)
                    }
                }
            }
            HStack(spacing: 8) {
                decisionButton(title: "Skip", icon: "xmark", value: "rejected")
                decisionButton(title: "Keep", icon: "checkmark", value: "approved")
                Button(action: onEdit) {
                    Label("Edit", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("clipEdit")
                Button(action: onPost) {
                    Label("Post", systemImage: "paperplane.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.purple)
                .accessibilityIdentifier("clipPost")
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

/// Top of the Reels feed: how many are kept and one button that saves them all to Photos.
struct ReelsSaveBar: View {
    @ObservedObject var model: ClipFeedModel

    private var queue: ReelExportQueue { model.queue }

    var body: some View {
        Group {
            switch queue.phase {
            case .running:
                running
            case .waiting:
                status(icon: "pause.circle.fill", color: .orange,
                       text: "Paused while you were away. Carrying on\u{2026}", action: nil)
            case .finished(let saved):
                status(icon: "checkmark.circle.fill", color: .green,
                       text: saved == 1 ? "1 Reel saved to Photos" : "\(saved) Reels saved to Photos",
                       action: ("OK", { queue.dismiss() }))
            case .failed(let message):
                status(icon: "exclamationmark.triangle.fill", color: .orange, text: message,
                       action: ("Try again", { queue.dismiss(); model.saveAllKept() }))
            case .idle:
                idle
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(.easeInOut(duration: 0.2), value: queue.phase)
    }

    @ViewBuilder
    private var idle: some View {
        let kept = model.keptCount
        let pending = model.pendingIds.count
        if kept > 0 {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(kept == 1 ? "1 kept Reel" : "\(kept) kept Reels").font(.subheadline.weight(.semibold))
                    Text(pending == 0 ? "All saved to Photos" : (pending == kept ? "Not saved yet" : "\(pending) to save"))
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                if pending > 0 {
                    Button {
                        model.saveAllKept()
                    } label: {
                        Label(pending == kept ? "Save all to Photos" : "Save \(pending) to Photos",
                              systemImage: "square.and.arrow.down.on.square.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Theme.gradient, in: Capsule())
                            .foregroundStyle(Color.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reelsSaveAll")
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                        .accessibilityLabel("All saved")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var running: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Saving \(min(queue.index + 1, queue.total)) of \(queue.total)")
                    .font(.subheadline.weight(.semibold))
                Text("\(Int(queue.overall * 100))%").font(.subheadline).foregroundStyle(Theme.secondaryText)
                Spacer()
                Button("Cancel") { queue.cancel() }
                    .font(.subheadline)
                    .accessibilityIdentifier("reelsSaveCancel")
            }
            ProgressView(value: queue.overall).tint(Theme.highlight)
            Text("You can leave the app. It carries on and tells you when it's done.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("reelsSaveProgress")
    }

    private func status(icon: String, color: Color, text: String, action: (String, () -> Void)?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.subheadline).lineLimit(3)
            Spacer()
            if let action {
                Button(action.0, action: action.1).font(.subheadline.weight(.semibold))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("reelsSaveStatus")
    }
}

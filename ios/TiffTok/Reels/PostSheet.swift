import AVFoundation
import SwiftUI
import TiffTokCore
import UIKit

/// Everything to get one Reel onto Instagram: the video, a cover, the caption, and Post (task 23).
struct PostSheet: View {
    @ObservedObject var model: ClipFeedModel
    let clipId: String

    @EnvironmentObject var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ReelsOverlaySetting.key) private var showOverlay = false

    @State private var reel: SavedReel?
    @State private var preparing = false
    @State private var error: String?
    @State private var frames: [(time: Double, image: UIImage)] = []
    @State private var coverTime: Double = 1
    @State private var coverSaved = true
    @State private var player: AVPlayer?
    @State private var shareURL: ShareItem?
    @State private var wentToInstagram = false
    @State private var askPosted = false
    @State private var copied = false

    private var state: ClipState? { model.clip(clipId) }
    private var fileURL: URL? { reel == nil ? nil : ReelStore.shared.fileURL(for: clipId) }
    private var route: ReelPostRoute { InstagramShare.route(for: fileURL, duration: state?.duration ?? 0) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    videoCard
                    if reel != nil {
                        coverPicker
                    }
                    captionCard
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.red.opacity(0.9))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    actions
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle(state?.title.isEmpty == false ? state!.title : "Post Reel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("postSheetDone")
                }
            }
        }
        .preferredColorScheme(.dark)
        .readOnlyToast()
        .measuresEditTime(.export, episodeId: model.episodeId)
        .task { await prepare() }
        .onChange(of: scenePhase) { phase in
            // Back from Instagram: ask once whether it went up.
            if phase == .active, wentToInstagram, state?.postedAt == nil {
                wentToInstagram = false
                askPosted = true
            }
        }
        .sheet(item: $shareURL) { item in
            ShareSheet(url: item.url).presentationDetents([.medium, .large])
        }
        .onDisappear { player?.pause() }
    }

    // MARK: Video

    private var videoCard: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card)
            if let player {
                LoopingPlayer(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                if showOverlay { ReelsOverlay().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)) }
            } else {
                VStack(spacing: 10) {
                    if preparing {
                        let p = model.queue.currentId == clipId ? model.queue.progress : 0
                        ProgressView(value: p).frame(width: 140)
                        Text(p > 0 ? "Getting it ready \(Int(p * 100))%" : "Getting it ready")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if player != nil {
                ReelsOverlayToggle(isOn: $showOverlay).padding(10)
            }
        }
        .aspectRatio(9.0 / 16.0, contentMode: .fit)
        .frame(maxWidth: 240)
        .frame(maxWidth: .infinity)
    }

    // MARK: Cover

    private var coverPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Cover").font(.subheadline.weight(.semibold))
                Spacer()
                Text("Saved to Photos beside the Reel")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(frames.enumerated()), id: \.offset) { _, frame in
                        let selected = abs(frame.time - coverTime) < 0.01
                        Button {
                            coverTime = frame.time
                            coverSaved = false
                            player?.seek(to: CMTime(seconds: frame.time, preferredTimescale: 600))
                        } label: {
                            Image(uiImage: frame.image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 54, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(selected ? Theme.highlight : Color.white.opacity(0.1),
                                                lineWidth: selected ? 3 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cover at \(Int(frame.time)) seconds")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        .card()
    }

    // MARK: Caption

    private var captionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Caption").font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    UIPasteboard.general.string = state?.caption ?? ""
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled((state?.caption ?? "").isEmpty)
                .accessibilityIdentifier("postCopyCaption")
            }
            Text((state?.caption ?? "").isEmpty ? "No caption yet. Add one in Edit." : state!.caption)
                .font(.callout)
                .foregroundStyle((state?.caption ?? "").isEmpty ? Theme.secondaryText : Color.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .card()
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: 12) {
            if askPosted {
                postedPrompt
            }
            Button {
                Task { await post() }
            } label: {
                Label("Post to Instagram", systemImage: "paperplane.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(reel == nil)
            .opacity(reel == nil ? 0.5 : 1)
            .accessibilityIdentifier("postToInstagram")

            if reel != nil {
                Text(ReelPostRoute.explanation(route, duration: state?.duration ?? 0))
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button {
                    if let url = fileURL { shareURL = ShareItem(url: url, caption: state?.caption ?? "") }
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(fileURL == nil)
                .accessibilityIdentifier("postShare")

                postedButton
            }
            .controlSize(.large)

            if reel?.videoAssetId != nil {
                Label("Saved to Photos", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(Color.green.opacity(0.9))
            }
        }
    }

    private var postedButton: some View {
        let posted = state?.postedAt
        return Button {
            Task { await model.setPosted(clipId, posted: posted == nil, auth: auth) }
        } label: {
            Label(posted.map { "Posted \(Self.shortDate($0))" } ?? "Mark as posted",
                  systemImage: posted == nil ? "checkmark.seal" : "checkmark.seal.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(posted == nil ? Color.white : Color.green)
        .accessibilityHint(posted == nil ? "" : "Tap to undo")
        .accessibilityIdentifier("postMarkPosted")
    }

    private var postedPrompt: some View {
        HStack(spacing: 12) {
            Image(systemName: "questionmark.bubble.fill").foregroundStyle(Theme.highlight)
            Text("Posted it?").font(.subheadline.weight(.semibold))
            Spacer()
            Button("Not yet") { askPosted = false }
                .buttonStyle(.bordered).controlSize(.small)
            Button("Mark as posted") {
                askPosted = false
                Task { await model.setPosted(clipId, posted: true, auth: auth) }
            }
            .buttonStyle(.borderedProminent).tint(Theme.purple).controlSize(.small)
            .accessibilityIdentifier("postedPromptYes")
        }
        .card()
        .transition(.opacity)
    }

    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    // MARK: Work

    private func prepare() async {
        guard reel == nil, let job = model.job(clipId) else { return }
        preparing = true
        defer { preparing = false }
        do {
            let saved = try await model.queue.saveOne(job)
            reel = saved
            coverTime = saved.coverTime
            if let url = ReelStore.shared.fileURL(for: clipId) {
                let p = AVPlayer(url: url)
                p.isMuted = true
                player = p
                p.play()
                await loadFrames(url: url, duration: saved.duration)
            }
        } catch {
            self.error = friendlyMessage(for: error)
        }
    }

    private func loadFrames(url: URL, duration: Double) async {
        guard duration > 0 else { return }
        var times: [Double] = [coverTime]
        let count = 8
        for i in 0..<count {
            times.append(duration * (Double(i) + 0.5) / Double(count))
        }
        times = Array(Set(times.map { ($0 * 10).rounded() / 10 })).sorted()
        var out: [(time: Double, image: UIImage)] = []
        for t in times {
            if let img = await PhotoAlbum.frame(of: url, at: t, maxWidth: 180) { out.append((t, img)) }
        }
        frames = out
        if let first = out.min(by: { abs($0.time - coverTime) < abs($1.time - coverTime) }) { coverTime = first.time }
    }

    private func post() async {
        guard let reel else { return }
        error = nil
        player?.pause()
        // A new cover goes to Photos first, so it's there to pick in Instagram.
        if !coverSaved, let url = fileURL, !DemoMode.isOn,
           let image = await PhotoAlbum.frame(of: url, at: coverTime) {
            _ = try? await PhotoAlbum.save(image: image, album: model.queue.albumName)
            coverSaved = true
        }
        let caption = state?.caption ?? ""
        let r = route
        let opened = await InstagramShare.open(r, file: fileURL, videoAssetId: reel.videoAssetId, caption: caption)
        if opened {
            wentToInstagram = true
        } else if let url = fileURL {
            shareURL = ShareItem(url: url, caption: caption)
            wentToInstagram = true
        }
        if !caption.isEmpty { auth.showNotice("Caption copied", icon: "doc.on.doc.fill", seconds: 2.5) }
    }
}

/// A muted looping player for a finished file.
private struct LoopingPlayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer?.videoGravity = .resizeAspect
        view.playerLayer?.player = player
        player.actionAtItemEnd = .none
        context.coordinator.observer = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main
        ) { [weak player] _ in
            player?.seek(to: .zero)
            player?.play()
        }
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ view: PlayerLayerView, coordinator: Coordinator) {
        if let o = coordinator.observer { NotificationCenter.default.removeObserver(o) }
        view.playerLayer?.player = nil
    }

    final class Coordinator {
        var observer: NSObjectProtocol?
    }
}

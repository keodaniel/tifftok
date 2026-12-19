import AVFoundation
import AVKit
import SwiftUI
import TiffTokCore

/// Plays stretches of the original video from Script review, so a Reel, an off-topic section or a
/// "Your call" part can be heard before it is approved. The original opens from Photos the first time
/// something is played (or the transcript editor opens), never just for reading the script.
/// Script times are seconds in the original recording, so the player's clock is the transcript's.
@MainActor
final class ScriptPreview: ObservableObject {
    /// What is playing: the row's id, its label and the stretch in source seconds.
    struct Stretch: Equatable {
        let id: String
        let label: String
        let start: Double
        let end: Double
    }

    let assetId: String?
    let player = AVPlayer()
    private(set) lazy var playback: EditorPlayback = EditorPlayback(player: player)

    @Published private(set) var current: Stretch?
    @Published private(set) var isPlaying = false
    @Published private(set) var ready = false
    @Published private(set) var opening: OpeningStatus = .opening
    @Published private(set) var errorMessage: String?
    /// Bumped by Try again; the screen's task restarts on it.
    @Published private(set) var attempt = 0
    /// Set once something asked for the video, so the screen starts opening it.
    @Published private(set) var wanted = false

    private var boundaryObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var pendingPlay: Stretch?

    init(assetId: String?) {
        self.assetId = assetId
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let playing = p.timeControlStatus != .paused
            DispatchQueue.main.async {
                guard let self else { return }
                self.isPlaying = playing
                PlaybackAudio.set(self, audible: playing)
            }
        }
    }

    /// True when the original video is on this phone, so playback can work at all.
    var canPlay: Bool { assetId != nil }

    /// Plays `stretch` from its start and pauses at its end. Tapping the playing row again pauses it.
    func play(_ stretch: Stretch) {
        guard canPlay else { return }
        if current == stretch, isPlaying {
            player.pause()
            return
        }
        current = stretch
        guard ready else {
            pendingPlay = stretch
            wanted = true
            return
        }
        start(stretch)
    }

    /// Asks for the video without playing anything (the transcript editor opened).
    func prepare() {
        guard canPlay else { return }
        wanted = true
    }

    func togglePause() {
        guard ready else { return }
        if isPlaying { player.pause() } else if let current { resume(current) }
    }

    /// Stops playback and hides the mini player.
    func close() {
        player.pause()
        clearBoundary()
        current = nil
        pendingPlay = nil
    }

    func retry() {
        if let assetId, !ready { VideoLoader.restart(localId: assetId) }
        errorMessage = nil
        opening = .opening
        attempt += 1
    }

    /// Opens the original from Photos (with iCloud progress). Call from a `.task(id: attempt)` once `wanted`.
    func load() async {
        guard let assetId, wanted, !ready else { return }
        let thisAttempt = attempt
        errorMessage = nil
        opening = .opening
        do {
            let (asset, _) = try await OriginalVideo.open(localId: assetId) { [weak self] status in
                guard let self, self.attempt == thisAttempt, !self.ready else { return }
                self.opening = status
            }
            guard attempt == thisAttempt else { return }
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            ready = true
            if let pendingPlay {
                self.pendingPlay = nil
                start(pendingPlay)
            }
        } catch {
            if error is CancellationError || Task.isCancelled || attempt != thisAttempt { return }
            errorMessage = friendlyMessage(for: error)
        }
    }

    /// Pauses and lets go of the observers when the screen goes away.
    func stop() {
        player.pause()
        clearBoundary()
        PlaybackAudio.set(self, audible: false)
    }

    private func start(_ stretch: Stretch) {
        player.seek(to: CMTime(seconds: max(0, stretch.start), preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        resume(stretch)
    }

    /// Plays on from wherever the player is, stopping at the stretch's end.
    private func resume(_ stretch: Stretch) {
        let now = player.currentTime().seconds
        if !now.isFinite || now >= stretch.end - 0.05 || now < stretch.start - 0.5 {
            player.seek(to: CMTime(seconds: max(0, stretch.start), preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        clearBoundary()
        let end = NSValue(time: CMTime(seconds: stretch.end, preferredTimescale: 600))
        boundaryObserver = player.addBoundaryTimeObserver(forTimes: [end], queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.current == stretch else { return }
                self.player.pause()
            }
        }
        player.playImmediately(atRate: 1)
    }

    private func clearBoundary() {
        if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
        boundaryObserver = nil
    }
}

/// The small player pinned above Script review's buttons while a stretch plays.
struct ScriptMiniPlayer: View {
    @ObservedObject var preview: ScriptPreview

    var body: some View {
        if let current = preview.current {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform").foregroundStyle(Theme.highlight)
                    Text(current.label)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(formatDuration(current.start)) to \(formatDuration(current.end))")
                        .font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    Button { preview.close() } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Theme.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close the preview")
                    .accessibilityIdentifier("scriptPreviewClose")
                }
                if let message = preview.errorMessage {
                    HStack {
                        Text(message).font(.caption).foregroundStyle(.orange)
                        Spacer(minLength: 0)
                        Button("Try again") { preview.retry() }.font(.caption.weight(.semibold))
                    }
                } else if !preview.ready {
                    OpeningVideoView(status: preview.opening) { preview.retry() }
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    VideoPlayer(player: preview.player)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .frame(maxHeight: 170)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("scriptMiniPlayer")
        }
    }
}

/// A round play or pause button for a row in Script review.
struct ScriptPlayButton: View {
    let playing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                .font(.title2)
                .foregroundStyle(Theme.highlight)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Pause" : "Play")
    }
}

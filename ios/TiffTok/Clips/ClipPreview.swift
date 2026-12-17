import AVFoundation
import Combine
import SwiftUI

/// The player behind a clip preview (task 25, fix G): loops, pauses, scrubs, and can wait paused
/// at a chosen moment, so an edit can be checked without sitting through the whole Reel again.
@MainActor
final class ClipPreview: ObservableObject {
    let player = AVPlayer()
    /// Seconds into the clip.
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    /// Whether the preview should be playing (it loops at the end while this is on).
    @Published private(set) var isPlaying = false
    @Published private(set) var isMuted = true

    private var builtId: UUID?
    private var endObserver: NSObjectProtocol?
    private var timeObserver: Any?
    private var scrubbing = false
    private var resumeAfterScrub = false

    init() {
        player.isMuted = true
        player.actionAtItemEnd = .none
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10), queue: .main
        ) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, !self.scrubbing else { return }
                let s = t.seconds
                self.time = s.isFinite ? min(max(0, s), self.duration) : 0
            }
        }
    }

    /// Shows `built`, waiting at `start` seconds; plays from there when `play` is true.
    /// Loading the clip that is already showing changes nothing.
    func load(_ built: BuiltClip, at start: Double = 0, play: Bool) {
        guard builtId != built.id else { return }
        builtId = built.id
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        let item = built.makePlayerItem()
        duration = built.duration
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        player.replaceCurrentItem(with: item)
        seek(to: start)
        if play { autoplay() } else { pause() }
    }

    /// Lets go of the clip (the card scrolled away or the editor closed).
    func stop() {
        pause()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player.replaceCurrentItem(with: nil)
        builtId = nil
        time = 0
    }

    func play() {
        guard player.currentItem != nil else { return }
        if duration > 0, time >= duration - 0.05 { seek(to: 0) }
        isPlaying = true
        player.play()
        updateAudio()
    }

    /// Starts playback the app chose to start (not a tap). Demo UI tests can switch this off.
    func autoplay() {
        if DemoMode.noAutoplay { pause() } else { play() }
    }

    func pause() {
        isPlaying = false
        player.pause()
        updateAudio()
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        player.isMuted = muted
        updateAudio()
    }

    func seek(to seconds: Double) {
        let t = min(max(0, seconds), max(0, duration - 0.05))
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        time = t
    }

    // MARK: scrubbing

    func beginScrub() {
        guard !scrubbing else { return }
        scrubbing = true
        resumeAfterScrub = isPlaying
        if isPlaying { pause() }
    }

    func scrub(to seconds: Double) {
        seek(to: seconds)
    }

    func endScrub() {
        scrubbing = false
        if resumeAfterScrub { play() }
        resumeAfterScrub = false
    }

    // MARK: private

    private func reachedEnd() {
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        time = 0
        if isPlaying { player.play() }
    }

    private func updateAudio() {
        PlaybackAudio.set(self, audible: isPlaying && !isMuted)
    }
}

/// Play or pause, a scrub bar with the time, and sound on or off, under or over a clip preview.
struct ClipPreviewControls: View {
    @ObservedObject var preview: ClipPreview
    @Binding var muted: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button { preview.toggle() } label: {
                Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill").frame(width: 22, height: 22)
            }
            .accessibilityLabel(preview.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("clipPreviewPlay")

            Slider(
                value: Binding(get: { preview.time }, set: { preview.scrub(to: $0) }),
                in: 0...max(0.1, preview.duration),
                onEditingChanged: { editing in editing ? preview.beginScrub() : preview.endScrub() })
            .accessibilityLabel("Position")
            .accessibilityIdentifier("clipPreviewScrub")

            Text("\(Self.clock(preview.time)) / \(Self.clock(preview.duration))")
                .font(.caption2.monospacedDigit())
                .fixedSize()

            Button { muted.toggle() } label: {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 22, height: 22)
            }
            .accessibilityLabel(muted ? "Turn sound on" : "Turn sound off")
            .accessibilityIdentifier("clipPreviewSound")
        }
        .font(.footnote)
        .foregroundStyle(.white)
        .tint(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.55), in: Capsule())
        .onChange(of: muted, initial: true) { _, m in preview.setMuted(m) }
    }

    /// "0:07", "1:05".
    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

import Combine
import SwiftUI
import TiffTokCore

/// The work behind the episode screen's two tabs, kept for as long as the screen is open (task 28).
///
/// Before this, the Clips feed and the Full episode tab each made their own model when shown, so
/// switching tabs threw one away: its iCloud download was cancelled and started again from 0% in
/// the other tab, a Reel batch lost its renderer, and the full episode only got going once you
/// waited for the clips. Now both models live here, open the original together (one shared
/// download), and the full episode builds its preview while you look at the clips.
@MainActor
final class EpisodeWork: ObservableObject {
    /// Made on first use and kept; not published, so asking for one inside `body` changes nothing.
    private(set) var clips: ClipFeedModel?
    private(set) var full: FullEpisodeModel?
    /// Bumped by Try again on either tab, so the screen's open task runs again.
    @Published private(set) var attempt = 0
    private var watchers: [AnyCancellable] = []

    func clipsModel(episodeId: String, assetId: String, bundle: EditBundle, serverClips: [Clip],
                    style: CaptionStyle, showName: String) -> ClipFeedModel {
        if let clips { return clips }
        let made = ClipFeedModel(episodeId: episodeId, assetId: assetId, bundle: bundle,
                                 serverClips: serverClips, style: style, showName: showName)
        clips = made
        watchers.append(made.$videoAttempt.dropFirst().sink { [weak self] _ in self?.retried() })
        return made
    }

    func fullModel(episodeId: String, assetId: String?, bundle: EditBundle, names: HostNames) -> FullEpisodeModel {
        if let full { return full }
        let made = FullEpisodeModel(episodeId: episodeId, assetId: assetId, bundle: bundle, names: names)
        full = made
        watchers.append(made.$videoAttempt.dropFirst().sink { [weak self] _ in self?.retried() })
        return made
    }

    private func retried() {
        // Off the publisher's own change, so the screen sees the new attempt as one update.
        Task { @MainActor [weak self] in self?.attempt &+= 1 }
    }

    /// Opens the original for both tabs at once. They wait on the same open, so the video comes
    /// down from iCloud once, and each tab shows its own progress. Cancelled when the screen goes.
    func openVideos() async {
        let clips = self.clips
        let full = self.full
        await withTaskGroup(of: Void.self) { group in
            if let clips { group.addTask { await clips.loadVideo() } }
            if let full { group.addTask { await full.loadVideo() } }
        }
    }
}

/// The full episode's progress on the Clips tab (task 28): a spinner or bar and one short line.
/// Tapping it opens the Full episode tab. Hidden once the full episode is ready.
struct FullEpisodeStatusLine: View {
    @ObservedObject var model: FullEpisodeModel
    let open: () -> Void

    var body: some View {
        let activity = model.activity
        if activity.isShown {
            Button(action: open) {
                HStack(spacing: 8) {
                    if activity.isBusy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: activity == .readyToShare ? "square.and.arrow.up" : "exclamationmark.circle")
                            .foregroundStyle(Theme.highlight)
                    }
                    Text(activity.text)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .accessibilityIdentifier("fullEpisodeStatusText")
                    Spacer(minLength: 0)
                    if let fraction = activity.fraction {
                        ProgressView(value: fraction).frame(width: 60)
                    }
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("fullEpisodeStatus")
        }
    }
}

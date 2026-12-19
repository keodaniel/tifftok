import Foundation

/// What the full episode is doing, for the line on the Clips tab (task 28). The full episode
/// gets ready alongside the clips, so this says how far it has got without leaving the clips.
public enum FullEpisodeActivity: Equatable, Sendable {
    /// Asking Photos for the original video.
    case opening
    /// The original is coming down from iCloud. Percent, or nil before the first report.
    case downloading(percent: Int?)
    /// iCloud has stopped sending. The Full episode tab has Try again.
    case stalled
    /// The video is open and the preview is being put together.
    case building
    /// The 1080p episode is being exported.
    case exporting(percent: Int)
    /// The audio for podcast apps is being exported.
    case exportingAudio(percent: Int)
    /// An export finished and its files wait to be shared on the Full episode tab.
    case readyToShare
    /// The video couldn't be opened, or the preview couldn't be built.
    case failed
    /// Ready to watch, or nothing to get ready.
    case ready

    /// One short line, starting with "Full episode".
    public var text: String {
        switch self {
        case .opening: return "Full episode: opening the original video"
        case .downloading(let percent):
            return "Full episode: downloading from iCloud" + (percent.map { " \($0)%" } ?? "")
        case .stalled: return "Full episode: still waiting for iCloud"
        case .building: return "Full episode: building the preview"
        case .exporting(let percent): return "Full episode: exporting \(percent)%"
        case .exportingAudio(let percent): return "Full episode: exporting audio \(percent)%"
        case .readyToShare: return "Full episode: export finished, tap to share"
        case .failed: return "Full episode: couldn't get ready, tap to see why"
        case .ready: return "Full episode: ready"
        }
    }

    /// 0...1 for a progress bar, when there is a percentage.
    public var fraction: Double? {
        switch self {
        case .downloading(let percent): return percent.map { Self.clamp($0) }
        case .exporting(let percent), .exportingAudio(let percent): return Self.clamp(percent)
        default: return nil
        }
    }

    /// Still working: the line shows a spinner.
    public var isBusy: Bool {
        switch self {
        case .opening, .downloading, .building, .exporting, .exportingAudio: return true
        case .stalled, .readyToShare, .failed, .ready: return false
        }
    }

    /// Worth a line on the Clips tab. Ready says nothing: the tab itself is the news.
    public var isShown: Bool { self != .ready }

    private static func clamp(_ percent: Int) -> Double { Double(min(100, max(0, percent))) / 100 }
}

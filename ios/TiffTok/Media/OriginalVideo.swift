import AVFoundation
import SwiftUI
import TiffTokCore

/// What a screen shows while it opens the original video from Photos (task 25, fix H).
enum OpeningStatus: Equatable {
    /// Asking Photos for the video. A video already on the phone usually opens from here.
    case opening
    /// Photos is downloading the original from iCloud. Percent, or nil before the first report.
    case downloading(Int?)
    /// No progress for a while. The screen explains why and offers Try again.
    case stalled(Int?)
}

enum OriginalVideo {
    /// Opens the episode's original video, reporting iCloud progress and a stall to `status`
    /// on the main actor. Cancelling the calling task cancels the Photos request.
    @MainActor
    static func open(
        localId: String, status: @escaping @MainActor (OpeningStatus) -> Void
    ) async throws -> (AVAsset, VideoInfo) {
        status(.opening)
        try await VideoLoader.ensureAccess()
        let monitor = DownloadMonitor(status: status)
        monitor.start()
        defer { monitor.stop() }
        AppLog.info(.media, "Opening the original video")
        let asset = try await VideoLoader.requestAsset(localId: localId) { value in
            Task { @MainActor in monitor.report(value) }
        }
        let info = try await VideoLoader.info(asset)
        AppLog.info(.media, monitor.sawDownload ? "Original video downloaded from iCloud" : "Original video opened")
        return (asset, info)
    }
}

/// Turns Photos' progress reports into an `OpeningStatus`, and notices when they stop.
@MainActor
private final class DownloadMonitor {
    private var watch = DownloadWatch()
    private var stalled = false
    private var ticker: Task<Void, Never>?
    private var stopped = false
    private let status: @MainActor (OpeningStatus) -> Void
    private(set) var sawDownload = false

    init(status: @escaping @MainActor (OpeningStatus) -> Void) { self.status = status }

    func start() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.check()
            }
        }
    }

    func stop() {
        stopped = true
        ticker?.cancel()
    }

    func report(_ value: Double) {
        guard !stopped else { return }
        if !sawDownload {
            sawDownload = true
            AppLog.info(.media, "The original is in iCloud; Photos is downloading it")
        }
        guard watch.report(value) else { return }
        if stalled {
            stalled = false
            AppLog.info(.media, "iCloud download moving again at \(watch.percent ?? 0)%")
        }
        status(.downloading(watch.percent))
    }

    private func check() {
        guard !stopped, !stalled, watch.isStalled() else { return }
        stalled = true
        AppLog.error(.media, "No progress from Photos for \(Int(watch.stallAfter)) s"
            + (watch.percent.map { " (at \($0)%)" } ?? " (nothing downloaded yet)"))
        status(.stalled(watch.percent))
    }
}

/// The placeholder a screen shows until the original video is open: a spinner, the iCloud
/// download's progress, or, when Photos has gone quiet, why and a Try again button.
struct OpeningVideoView: View {
    let status: OpeningStatus
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            switch status {
            case .opening:
                ProgressView()
                Text("Opening the original video")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            case .downloading(let percent):
                Image(systemName: "icloud.and.arrow.down").font(.title2).foregroundStyle(Theme.highlight)
                Text("Downloading the original from iCloud")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                if let percent {
                    ProgressView(value: Double(percent), total: 100).frame(maxWidth: 220)
                    Text("\(percent)%").font(.footnote.monospacedDigit())
                        .accessibilityIdentifier("videoDownloadPercent")
                } else {
                    ProgressView()
                }
            case .stalled(let percent):
                Image(systemName: "icloud.slash").font(.title2).foregroundStyle(Theme.highlight)
                Text("Still waiting for iCloud").font(.headline)
                Text(stalledMessage(percent))
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                Button("Try again", action: retry)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("videoRetry")
            }
        }
        .padding()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openingVideo")
    }

    private func stalledMessage(_ percent: Int?) -> String {
        let got = percent.map { "Photos got \($0)% of the original, then stopped. " }
            ?? "Photos hasn't started downloading the original. "
        return got + "Wi-Fi usually fixes this, or let Photos use cellular data in Settings, then try again."
    }
}

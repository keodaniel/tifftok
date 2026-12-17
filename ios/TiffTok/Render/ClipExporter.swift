import AVFoundation
import SwiftUI
import UIKit

enum ClipExportError: LocalizedError {
    case failed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        case .cancelled: return "The export was cancelled."
        }
    }
}

private final class SessionBox: @unchecked Sendable {
    let session: AVAssetExportSession
    init(_ session: AVAssetExportSession) { self.session = session }
}

enum ClipExporter {
    /// Renders the clip to an mp4 in the temporary folder. `progress` runs on the main actor, 0...1.
    @MainActor
    static func export(_ built: BuiltClip, name: String,
                       progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        guard let session = AVAssetExportSession(
            asset: built.composition, presetName: AVAssetExportPresetHighestQuality)
        else { throw ClipExportError.failed("This phone can't export the clip.") }

        let safe = name.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let base = safe.isEmpty ? "clip" : String(safe.prefix(40))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(base)-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)

        session.outputURL = url
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        session.videoComposition = built.videoComposition
        if let mix = built.audioMix { session.audioMix = mix }

        let box = SessionBox(session)
        let poll = Task { @MainActor in
            while !Task.isCancelled {
                progress(Double(box.session.progress))
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        // Cancelling the calling task stops the export (batch export's Cancel, or iOS ending background time).
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                box.session.exportAsynchronously { cont.resume() }
            }
        } onCancel: {
            box.session.cancelExport()
        }
        poll.cancel()

        switch session.status {
        case .completed:
            progress(1)
            return url
        case .cancelled:
            throw ClipExportError.cancelled
        default:
            throw ClipExportError.failed("The export didn't finish. Make sure there's free space on your phone, then try again.")
        }
    }
}

/// What the share sheet shows: the file and the caption (also copied to the clipboard).
struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
    let caption: String
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

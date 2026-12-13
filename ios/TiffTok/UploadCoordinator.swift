import Foundation
import PhotosUI
import SwiftUI

/// Picks a video from Photos and (M2) turns it into an audio-only episode.
@MainActor
final class UploadCoordinator: ObservableObject {
    enum State: Equatable {
        case idle
        case preparing(String)
    }

    @Published var state: State = .idle

    func start(_ item: PhotosPickerItem) async {
        state = .preparing("Getting ready...")
        // M2: 1. extract audio to source.m4a (AVAssetExportSession, AppleM4A, 64 kbps mono)
        // M2: 2. Vision faces on ~40 frames -> setup.hosts; mouth track at 5 samples/s per host
        // M2: 3. APIClient.createEpisode(source: "audio", asset:, setup:), putMouth, uploadPart loop
        //        in a background URLSession, then complete()
        // M2: store item.itemIdentifier (PHAsset id) with the episode
        try? await Task.sleep(nanoseconds: 600_000_000)
        state = .idle
    }
}

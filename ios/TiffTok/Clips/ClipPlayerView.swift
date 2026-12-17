import AVFoundation
import SwiftUI
import UIKit

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
}

/// Looping preview of a built clip. Muted by default; the owner decides when it plays.
struct ClipPlayerView: UIViewRepresentable {
    let built: BuiltClip
    var isPlaying: Bool
    var isMuted: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer?.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        let c = context.coordinator
        if c.builtId != built.id {
            c.attach(built: built, to: view)
        }
        c.player?.isMuted = isMuted
        if isPlaying { c.player?.play() } else { c.player?.pause() }
        PlaybackAudio.set(c, audible: isPlaying && !isMuted)
    }

    static func dismantleUIView(_ view: PlayerLayerView, coordinator: Coordinator) {
        PlaybackAudio.set(coordinator, audible: false)
        coordinator.detach()
        view.playerLayer?.player = nil
    }

    @MainActor
    final class Coordinator {
        var builtId: UUID?
        var player: AVPlayer?
        private var observer: NSObjectProtocol?

        func attach(built: BuiltClip, to view: PlayerLayerView) {
            detach()
            let item = built.makePlayerItem()
            let p = AVPlayer(playerItem: item)
            p.isMuted = true
            p.actionAtItemEnd = .none
            // Loop by seeking back to the start when the item ends.
            observer = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak p] _ in
                p?.seek(to: .zero)
                p?.play()
            }
            view.playerLayer?.player = p
            player = p
            builtId = built.id
        }

        func detach() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            player?.pause()
            player = nil
            builtId = nil
        }
    }
}

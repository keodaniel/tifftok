import AVFoundation
import SwiftUI
import UIKit

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
}

/// Shows a clip preview's picture. `ClipPreview` owns the player: what plays, looping, pause and sound.
struct ClipPlayerView: UIViewRepresentable {
    let preview: ClipPreview

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer?.videoGravity = .resizeAspect
        view.playerLayer?.player = preview.player
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer?.player !== preview.player { view.playerLayer?.player = preview.player }
    }

    static func dismantleUIView(_ view: PlayerLayerView, coordinator: ()) {
        view.playerLayer?.player = nil
    }
}

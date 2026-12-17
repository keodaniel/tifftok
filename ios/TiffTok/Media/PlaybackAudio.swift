import AVFoundation

/// How TiffTok's sound sits with the silent switch and with other apps (task 25, fix A).
///
/// Without a category iOS treats the app like a game: the silent switch mutes every preview.
/// TiffTok plays like a media app instead (`.playback`), so sound comes through in silent mode.
/// While nothing audible plays (muted looping clip previews), it mixes with other audio, so
/// Spotify keeps going; once a preview is unmuted, TiffTok takes the audio like a video app.
@MainActor
enum PlaybackAudio {
    private static var audiblePlayers = Set<ObjectIdentifier>()
    private static var exclusive: Bool?

    /// Called once at launch.
    static func configure() {
        apply(exclusive: false)
    }

    /// A player says whether it is playing with sound. Call again with `false` when it goes away.
    static func set(_ player: AnyObject, audible: Bool) {
        let id = ObjectIdentifier(player)
        if audible { audiblePlayers.insert(id) } else { audiblePlayers.remove(id) }
        apply(exclusive: !audiblePlayers.isEmpty)
    }

    private static func apply(exclusive wanted: Bool) {
        guard exclusive != wanted else { return }
        exclusive = wanted
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: wanted ? [] : [.mixWithOthers])
            if wanted { try session.setActive(true) }
            AppLog.info(.media, wanted ? "Audio: playing with sound" : "Audio: mixing with other apps")
        } catch {
            AppLog.error(.media, "Audio session: \(error.localizedDescription)")
        }
    }
}

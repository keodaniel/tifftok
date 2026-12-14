import AVFoundation
import CoreImage
import TiffTokCore

/// The editable parts of a clip that change what the picture looks like.
struct ClipSettings: Equatable {
    var start: Double
    var end: Double
    /// API layout name: "active_speaker", "split" or "wide".
    var layout: String
    var hook: String
    /// Subtitle text per word index within the clip; an empty string hides the word.
    var overrides: [String: String]
}

/// A composition ready to preview or export.
final class BuiltClip: @unchecked Sendable {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    let audioMix: AVMutableAudioMix?
    let duration: Double
    let id = UUID()

    init(composition: AVMutableComposition, videoComposition: AVMutableVideoComposition,
         audioMix: AVMutableAudioMix?, duration: Double) {
        self.composition = composition
        self.videoComposition = videoComposition
        self.audioMix = audioMix
        self.duration = duration
    }

    /// A fresh player item; every player needs its own.
    func makePlayerItem() -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = videoComposition
        if let audioMix { item.audioMix = audioMix }
        return item
    }
}

enum ClipCompositionError: LocalizedError {
    case noVideoTrack
    case insertFailed

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "The original video has no picture to work with."
        case .insertFailed: return "\(AppInfo.name) couldn't cut this clip out of the video."
        }
    }
}

enum ClipComposition {
    /// Fixed gain (dB) that brings the clip to -14 LUFS without pushing the true peak past -1.5 dB.
    static func gainDb(integratedLufs: Double?, truePeakDb: Double?) -> Double? {
        guard let lufs = integratedLufs, let peak = truePeakDb else { return nil }
        let toTarget: Double = -14 - lufs
        let peakRoom: Double = -1.5 - peak
        return min(toTarget, peakRoom)
    }

    private static func rect(_ box: [Double]?) -> CGRect? {
        guard let box, box.count >= 4 else { return nil }
        return CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
    }

    private static func shotSpecs(_ shots: [Shot], offset: Double, duration: Double) -> [ShotSpec] {
        var out: [ShotSpec] = []
        for s in shots {
            let a: Double = max(0, s.start - offset)
            let b: Double = min(duration, s.end - offset)
            if b <= a { continue }
            out.append(ShotSpec(start: a, end: b, kind: ClipLayoutKind(s.layout), speakers: s.speakers ?? []))
        }
        return out
    }

    /// Builds the composition for one clip. Shots are always planned here from the transcript, so an edit
    /// (trim, layout, subtitle text) shows up on the next build.
    static func build(asset: AVAsset, info: VideoInfo, bundle: EditBundle, settings: ClipSettings,
                      style: CaptionStyle) async throws -> BuiltClip {
        let duration: Double = settings.end - settings.start
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceVideo = videoTracks.first else { throw ClipCompositionError.noVideoTrack }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        let scale: CMTimeScale = 600
        let range = CMTimeRange(
            start: CMTime(seconds: settings.start, preferredTimescale: scale),
            duration: CMTime(seconds: duration, preferredTimescale: scale))

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ClipCompositionError.insertFailed }
        do {
            try videoTrack.insertTimeRange(range, of: sourceVideo, at: .zero)
        } catch {
            throw ClipCompositionError.insertFailed
        }

        var audioMix: AVMutableAudioMix?
        if let sourceAudio = audioTracks.first,
           let audioTrack = composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? audioTrack.insertTimeRange(range, of: sourceAudio, at: .zero)
            if let db = gainDb(integratedLufs: bundle.loudness?.integratedLufs, truePeakDb: bundle.loudness?.truePeakDb) {
                let params = AVMutableAudioMixInputParameters(track: audioTrack)
                let linear = Float(pow(10.0, db / 20.0))
                params.setVolume(linear, at: .zero)
                let mix = AVMutableAudioMix()
                mix.inputParameters = [params]
                audioMix = mix
            }
        }

        // Shots (planned on the phone) and captions, shifted to composition time.
        let voices = bundle.setup?.voices ?? [:]
        let planned = ShotPlanner.shots(
            for: bundle.transcript, start: settings.start, end: settings.end,
            layout: settings.layout, voices: voices)
        let shots = shotSpecs(planned, offset: settings.start, duration: duration)

        // Overrides index the whole transcript (as podclip captions.build and the web editor do).
        let overridden = CaptionLines.applyOverrides(bundle.transcript, settings.overrides)
        let edited = CaptionLines.clipWords(overridden, start: settings.start, end: settings.end)
        let shown = edited.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let lines: [CaptionLineSpec] = CaptionLines.lines(shown).map { line in
            let shifted = line.map { w in
                Word(start: w.start - settings.start, end: w.end - settings.start, text: w.text, speaker: w.speaker)
            }
            return CaptionLineSpec(words: shifted)
        }

        let hosts = bundle.setup?.hosts
        let spec = ClipRenderSpec(
            shots: shots, lines: lines, hook: settings.hook, hookSeconds: style.hookSeconds,
            leftBox: rect(hosts?.left?.box), rightBox: rect(hosts?.right?.box),
            naturalSize: CGSize(width: info.naturalWidth, height: info.naturalHeight),
            transform: info.transform, renderer: CaptionRenderer(style: style))

        let instruction = ClipInstruction(
            timeRange: CMTimeRange(start: .zero, duration: range.duration),
            trackID: videoTrack.trackID, spec: spec)
        let video = AVMutableVideoComposition()
        video.customVideoCompositorClass = ClipCompositor.self
        video.renderSize = CGSize(width: 1080, height: 1920)
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.instructions = [instruction]
        // Ask for SDR BT.709 so HDR sources are tone-mapped.
        video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        return BuiltClip(composition: composition, videoComposition: video, audioMix: audioMix, duration: duration)
    }
}

import AVFoundation
import Foundation

/// Pulls the audio out of the video into an AAC mono 48 kHz 64 kbps .m4a (about 30 MB per hour).
enum AudioExtractor {
    private final class Pump: @unchecked Sendable {
        var finished = false
    }

    static func extract(
        from asset: AVAsset, to url: URL, duration: Double,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else { throw MediaError.noAudio }
        try? FileManager.default.removeItem(at: url)

        let reader: AVAssetReader
        let writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: asset)
            writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        } catch {
            throw MediaError.readFailed(error.localizedDescription)
        }

        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcm)
        guard reader.canAdd(output) else { throw MediaError.readFailed("cannot add output") }
        reader.add(output)

        let aac: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aac)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw MediaError.readFailed("cannot add input") }
        writer.add(input)

        guard reader.startReading() else {
            throw MediaError.readFailed(reader.error?.localizedDescription ?? "reader")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw MediaError.readFailed(writer.error?.localizedDescription ?? "writer")
        }
        writer.startSession(atSourceTime: .zero)

        let pump = Pump()
        let queue = DispatchQueue(label: "com.tanktiff.tifftok.audio")
        let total = max(duration, 1)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData && !pump.finished {
                    guard let sample = output.copyNextSampleBuffer() else {
                        pump.finished = true
                        input.markAsFinished()
                        cont.resume()
                        return
                    }
                    if !input.append(sample) {
                        pump.finished = true
                        input.markAsFinished()
                        cont.resume()
                        return
                    }
                    let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    if t.isFinite { progress(min(1, max(0, t / total))) }
                }
            }
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw MediaError.readFailed(reader.error?.localizedDescription ?? "reader")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw MediaError.readFailed(writer.error?.localizedDescription ?? "writer")
        }
        progress(1)
    }
}

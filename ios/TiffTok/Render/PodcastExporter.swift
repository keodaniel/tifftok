import AVFoundation
import CoreMedia
import TiffTokCore

enum PodcastExportError: LocalizedError {
    case noAudio
    case failed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noAudio: return "The original video has no sound to export."
        case .failed(let message): return message
        case .cancelled: return "The export was cancelled."
        }
    }
}

/// Everything the writer needs, in plain values.
struct PodcastExportRequest {
    var keep: [[Double]]
    var sourceDuration: Double
    var loudness: Loudness?
    var targetLufs: Double
    var title: String
    var artist: String
    var chapters: [Chapter]
    var fileName: String
}

/// Moves samples from the reader to the writer on one serial queue. Only that queue touches it
/// after `start`, which is why it can be shared across threads.
private final class PodcastWriteJob: @unchecked Sendable {
    let reader: AVAssetReader
    let writer: AVAssetWriter
    let output: AVAssetReaderAudioMixOutput
    let audioInput: AVAssetWriterInput
    let chapterInput: AVAssetWriterInput?
    let chapterSamples: [CMSampleBuffer]
    let total: Double
    let onProgress: @Sendable (Double) -> Void
    let queue = DispatchQueue(label: "podcast.export")
    private let lock = NSLock()
    private var cancelFlag = false
    private var audioDone = false
    private var chapterDone = false
    private var chapterIndex = 0
    private var lastReported: Double = -1
    private var failure: String?

    init(reader: AVAssetReader, writer: AVAssetWriter, output: AVAssetReaderAudioMixOutput,
         audioInput: AVAssetWriterInput, chapterInput: AVAssetWriterInput?,
         chapterSamples: [CMSampleBuffer], total: Double, onProgress: @escaping @Sendable (Double) -> Void) {
        self.reader = reader
        self.writer = writer
        self.output = output
        self.audioInput = audioInput
        self.chapterInput = chapterInput
        self.chapterSamples = chapterSamples
        self.total = total
        self.onProgress = onProgress
    }

    func cancel() {
        lock.lock()
        cancelFlag = true
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelFlag
    }

    /// Runs the whole copy; returns the failure text, nil on success, "cancelled" when cancelled.
    func run() async -> String? {
        guard reader.startReading() else {
            return reader.error?.localizedDescription ?? "The audio couldn't be read."
        }
        guard writer.startWriting() else {
            return writer.error?.localizedDescription ?? "The file couldn't be written."
        }
        writer.startSession(atSourceTime: .zero)
        let group = DispatchGroup()
        group.enter()
        audioInput.requestMediaDataWhenReady(on: queue) { [self] in
            pumpAudio(group)
        }
        if let chapterInput {
            group.enter()
            chapterInput.requestMediaDataWhenReady(on: queue) { [self] in
                pumpChapters(chapterInput, group)
            }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            group.notify(queue: queue) { cont.resume() }
        }
        if isCancelled {
            writer.cancelWriting()
            reader.cancelReading()
            return "cancelled"
        }
        if let failure {
            writer.cancelWriting()
            return failure
        }
        await writer.finishWriting()
        if writer.status != .completed {
            return writer.error?.localizedDescription ?? "The file couldn't be finished."
        }
        return nil
    }

    private func pumpAudio(_ group: DispatchGroup) {
        if audioDone { return }
        while audioInput.isReadyForMoreMediaData {
            if isCancelled {
                reader.cancelReading()
                finishAudio(group)
                return
            }
            guard let buffer = output.copyNextSampleBuffer() else {
                if reader.status == .failed { failure = reader.error?.localizedDescription ?? "The audio couldn't be read." }
                finishAudio(group)
                return
            }
            let seconds: Double = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            if !audioInput.append(buffer) {
                failure = writer.error?.localizedDescription ?? "The file couldn't be written."
                reader.cancelReading()
                finishAudio(group)
                return
            }
            if total > 0 {
                let p: Double = min(1, max(0, seconds / total))
                if p - lastReported >= 0.01 {
                    lastReported = p
                    onProgress(p)
                }
            }
        }
    }

    private func finishAudio(_ group: DispatchGroup) {
        audioDone = true
        audioInput.markAsFinished()
        group.leave()
    }

    private func pumpChapters(_ input: AVAssetWriterInput, _ group: DispatchGroup) {
        if chapterDone { return }
        while input.isReadyForMoreMediaData {
            if chapterIndex < chapterSamples.count && !isCancelled {
                if !input.append(chapterSamples[chapterIndex]) {
                    failure = writer.error?.localizedDescription ?? "The chapters couldn't be written."
                    chapterDone = true
                    input.markAsFinished()
                    group.leave()
                    return
                }
                chapterIndex += 1
            } else {
                chapterDone = true
                input.markAsFinished()
                group.leave()
                return
            }
        }
    }
}

/// Audio-only export of the edited episode for podcast apps: AAC in an .m4a with the loudness gain
/// applied, title and artist, and a chapter track (task 20, section 3).
enum PodcastExporter {
    static let sampleRate: Double = 44100
    static let bitRate: Int = 128_000
    /// The raw value of AVTrackAssociationTypeChapterList.
    private static let chapterAssociation: String = "chap"

    /// The audio of the keep ranges as one composition, with the loudness gain and short ramps at joins.
    static func audioComposition(asset: AVAsset, keep rawKeep: [[Double]], sourceDuration: Double,
                                 gainDb: Double?) async throws -> (AVMutableComposition, AVMutableAudioMix?, Double) {
        let keep = EpisodeComposition.usable(rawKeep, sourceDuration: sourceDuration)
        guard !keep.isEmpty else { throw PodcastExportError.failed("There is nothing left to export.") }
        let sourceTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let sourceAudio = sourceTracks.first else { throw PodcastExportError.noAudio }
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw PodcastExportError.failed("This phone can't prepare the audio.") }

        let scale: CMTimeScale = 60000
        var cursor = CMTime.zero
        var joins: [Double] = []
        for (i, r) in keep.enumerated() {
            let range = CMTimeRange(start: CMTime(seconds: r[0], preferredTimescale: scale),
                                    duration: CMTime(seconds: r[1] - r[0], preferredTimescale: scale))
            do {
                try track.insertTimeRange(range, of: sourceAudio, at: cursor)
            } catch {
                throw PodcastExportError.failed("\(AppInfo.name) couldn't cut the audio out of the video.")
            }
            if i > 0 { joins.append(cursor.seconds) }
            cursor = CMTimeAdd(cursor, range.duration)
        }

        var mix: AVMutableAudioMix?
        if gainDb != nil || !joins.isEmpty {
            let linear: Float = Float(pow(10.0, (gainDb ?? 0) / 20.0))
            let params = AVMutableAudioMixInputParameters(track: track)
            params.setVolume(linear, at: .zero)
            let ramp: Double = EpisodeComposition.rampSeconds
            for t in joins {
                let down = CMTimeRange(start: CMTime(seconds: t - ramp, preferredTimescale: scale),
                                       duration: CMTime(seconds: ramp, preferredTimescale: scale))
                let up = CMTimeRange(start: CMTime(seconds: t, preferredTimescale: scale),
                                     duration: CMTime(seconds: ramp, preferredTimescale: scale))
                params.setVolumeRamp(fromStartVolume: linear, toEndVolume: 0, timeRange: down)
                params.setVolumeRamp(fromStartVolume: 0, toEndVolume: linear, timeRange: up)
            }
            let m = AVMutableAudioMix()
            m.inputParameters = [params]
            mix = m
        }
        return (composition, mix, cursor.seconds)
    }

    // MARK: Chapter track

    /// Chapter text format. MPEG-4 files (.m4a) want 3GPP timed text ("tx3g"); QuickTime text is
    /// kept as a switch for the speed/format tests.
    static var chapterTextIsQuickTime = false

    private static func textFormat() throws -> CMFormatDescription {
        var desc: CMFormatDescription?
        let status: OSStatus
        if chapterTextIsQuickTime {
            status = CMFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, mediaType: kCMMediaType_Text,
                mediaSubType: kCMTextFormatType_QTText, extensions: nil, formatDescriptionOut: &desc)
        } else {
            status = CMFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, mediaType: kCMMediaType_Text,
                mediaSubType: kCMTextFormatType_3GText, extensions: tx3gExtensions() as CFDictionary,
                formatDescriptionOut: &desc)
        }
        guard status == noErr, let made = desc else {
            throw PodcastExportError.failed("This phone can't write chapters.")
        }
        return made
    }

    /// The sample description a tx3g track needs: plain white text, no box, one font.
    private static func tx3gExtensions() -> [String: Any] {
        let black: [String: Any] = [
            kCMTextFormatDescriptionColor_Red as String: 0,
            kCMTextFormatDescriptionColor_Green as String: 0,
            kCMTextFormatDescriptionColor_Blue as String: 0,
            kCMTextFormatDescriptionColor_Alpha as String: 255,
        ]
        let white: [String: Any] = [
            kCMTextFormatDescriptionColor_Red as String: 255,
            kCMTextFormatDescriptionColor_Green as String: 255,
            kCMTextFormatDescriptionColor_Blue as String: 255,
            kCMTextFormatDescriptionColor_Alpha as String: 255,
        ]
        let box: [String: Any] = [
            kCMTextFormatDescriptionRect_Top as String: 0,
            kCMTextFormatDescriptionRect_Left as String: 0,
            kCMTextFormatDescriptionRect_Bottom as String: 0,
            kCMTextFormatDescriptionRect_Right as String: 0,
        ]
        let style: [String: Any] = [
            kCMTextFormatDescriptionStyle_StartChar as String: 0,
            kCMTextFormatDescriptionStyle_EndChar as String: 0,
            kCMTextFormatDescriptionStyle_Font as String: 1,
            kCMTextFormatDescriptionStyle_FontFace as String: 0,
            kCMTextFormatDescriptionStyle_ForegroundColor as String: white,
            kCMTextFormatDescriptionStyle_FontSize as String: 12,
        ]
        return [
            kCMTextFormatDescriptionExtension_DisplayFlags as String: 0,
            kCMTextFormatDescriptionExtension_BackgroundColor as String: black,
            kCMTextFormatDescriptionExtension_DefaultTextBox as String: box,
            kCMTextFormatDescriptionExtension_DefaultStyle as String: style,
            kCMTextFormatDescriptionExtension_HorizontalJustification as String: 0,
            kCMTextFormatDescriptionExtension_VerticalJustification as String: 0,
            kCMTextFormatDescriptionExtension_FontTable as String: ["1": "Sans-Serif"],
        ]
    }

    /// One text sample per chapter: a 16-bit length, then the UTF-8 title.
    private static func chapterSamples(_ marks: [ChapterMark], total: Double,
                                       format: CMFormatDescription) throws -> [CMSampleBuffer] {
        var out: [CMSampleBuffer] = []
        let scale: CMTimeScale = 1000
        for (i, mark) in marks.enumerated() {
            let end: Double = i + 1 < marks.count ? marks[i + 1].start : total
            let length: Double = max(0.1, end - mark.start)
            let text: Data = Data(mark.title.utf8.prefix(1000))
            var payload = Data()
            let n: UInt16 = UInt16(text.count)
            payload.append(UInt8(n >> 8))
            payload.append(UInt8(n & 0xFF))
            payload.append(text)
            if chapterTextIsQuickTime {
                // "encd" atom: QuickTime text is UTF-8 (without it players read it as MacRoman).
                // tx3g text is UTF-8 already.
                payload.append(contentsOf: [0x00, 0x00, 0x00, 0x0C, 0x65, 0x6E, 0x63, 0x64, 0x00, 0x00, 0x01, 0x00] as [UInt8])
            }

            var block: CMBlockBuffer?
            var status = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: payload.count,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                dataLength: payload.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard status == kCMBlockBufferNoErr, let buffer = block else {
                throw PodcastExportError.failed("This phone can't write chapters.")
            }
            status = payload.withUnsafeBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferReplaceDataBytes(
                    with: base, blockBuffer: buffer, offsetIntoDestination: 0, dataLength: payload.count)
            }
            guard status == kCMBlockBufferNoErr else {
                throw PodcastExportError.failed("This phone can't write chapters.")
            }

            var timing = CMSampleTimingInfo(
                duration: CMTime(seconds: length, preferredTimescale: scale),
                presentationTimeStamp: CMTime(seconds: mark.start, preferredTimescale: scale),
                decodeTimeStamp: .invalid)
            var size: Int = payload.count
            var sample: CMSampleBuffer?
            status = CMSampleBufferCreate(
                allocator: kCFAllocatorDefault, dataBuffer: buffer, dataReady: true,
                makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
            guard status == noErr, let made = sample else {
                throw PodcastExportError.failed("This phone can't write chapters.")
            }
            out.append(made)
        }
        return out
    }

    private static func metadataItem(_ identifier: AVMetadataIdentifier, _ text: String) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = text as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.extendedLanguageTag = "und"
        return item
    }

    // MARK: Export

    /// Writes the m4a to the temporary folder. `progress` runs on the main actor, 0...1. Cancelling the
    /// calling task stops the export and removes the partial file.
    @MainActor
    static func export(asset: AVAsset, request: PodcastExportRequest,
                       progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let gain: Double? = LoudnessMath.gainDb(
            integratedLufs: request.loudness?.integratedLufs, truePeakDb: request.loudness?.truePeakDb,
            target: request.targetLufs)
        let built = try await audioComposition(
            asset: asset, keep: request.keep, sourceDuration: request.sourceDuration, gainDb: gain)
        let composition = built.0
        let total: Double = built.2
        let tracks = try await composition.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw PodcastExportError.noAudio }

        let safe = request.fileName.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let base = safe.isEmpty ? "episode" : String(safe.prefix(40))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(base)-\(Int(Date().timeIntervalSince1970)).m4a")
        try? FileManager.default.removeItem(at: url)

        let reader: AVAssetReader
        let writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: composition)
            writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        } catch {
            throw PodcastExportError.failed("This phone can't start the export.")
        }

        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: pcm)
        output.alwaysCopiesSampleData = false
        if let mix = built.1 { output.audioMix = mix }
        guard reader.canAdd(output) else { throw PodcastExportError.failed("This phone can't read the audio.") }
        reader.add(output)

        let aac: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: bitRate,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aac)
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioInput) else { throw PodcastExportError.failed("This phone can't write the audio.") }
        writer.add(audioInput)

        // Chapters: a text track tied to the audio as its chapter list.
        let marks = PodcastChapters.marks(request.chapters, total: total)
        var chapterInput: AVAssetWriterInput?
        var samples: [CMSampleBuffer] = []
        if !marks.isEmpty {
            let format = try textFormat()
            samples = try chapterSamples(marks, total: total, format: format)
            let input = AVAssetWriterInput(mediaType: .text, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            input.marksOutputTrackAsEnabled = false
            input.languageCode = "eng"
            if writer.canAdd(input) {
                writer.add(input)
                if audioInput.canAddTrackAssociation(withTrackOf: input, type: chapterAssociation) {
                    audioInput.addTrackAssociation(withTrackOf: input, type: chapterAssociation)
                    chapterInput = input
                } else {
                    throw PodcastExportError.failed("This phone can't write chapters.")
                }
            } else {
                throw PodcastExportError.failed("This phone can't write chapters.")
            }
        }

        var items: [AVMetadataItem] = []
        let title = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = request.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { items.append(metadataItem(.iTunesMetadataSongName, title)) }
        if !artist.isEmpty { items.append(metadataItem(.iTunesMetadataArtist, artist)) }
        writer.metadata = items

        let job = PodcastWriteJob(
            reader: reader, writer: writer, output: output, audioInput: audioInput,
            chapterInput: chapterInput, chapterSamples: samples, total: total,
            onProgress: { p in Task { @MainActor in progress(p) } })

        let failure: String? = await withTaskCancellationHandler {
            await job.run()
        } onCancel: {
            job.cancel()
        }
        if let failure {
            NSLog("PODCAST_EXPORT_FAILED %@ | writer: %@ | reader: %@", failure,
                  String(describing: writer.error), String(describing: reader.error))
            try? FileManager.default.removeItem(at: url)
            if failure == "cancelled" || Task.isCancelled { throw PodcastExportError.cancelled }
            throw PodcastExportError.failed("The export didn't finish. Make sure there's free space on your phone, then try again.")
        }
        progress(1)
        return url
    }
}

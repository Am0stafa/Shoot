import AVFoundation

/// Reads one sound for a mix: at the mix's sample rate, every block at the
/// frame where its timestamp puts it.
///
/// The sound comes from the reader at its own rate and is resampled here. A
/// reader that resamples miscounts empty stretches: a sound at 44.1 kHz came
/// out 1.3 ms early for every second of silence before it, so music a minute
/// into an edit would be 76 ms off, and one at 16 kHz 3.9 ms late (macOS 27.2).
/// The preview's player doesn't, and neither does a reader that resamples
/// nothing.
nonisolated final class SoundReader {
    /// Samples that belong together.
    struct Block {
        /// Counted from where the mix starts.
        let start: Int
        let end: Int
        /// Interleaved.
        let samples: [Float]
    }

    let output: AVAssetReaderOutput
    private let channels: Int
    private let start: CMTime
    /// The sound's own rate.
    private let rate: Int
    private let resampler: SoundResampler?
    /// The frame after the last one read, at the sound's own rate.
    private var reached = 0
    /// The mix's frame that comes out next.
    private var place = 0
    private var pending: [Block] = []
    private var hasEnded = false

    /// Adds an output to `reader`. `mix` holds the sound's volumes, and
    /// `start` is the mix's first frame; what is before it is left out.
    init(track: AVAssetTrack, mix: AVAudioMix? = nil, channels: Int, from start: CMTime = .zero, reader: AVAssetReader) throws {
        let rate = Self.rate(of: track)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        if let parameters = mix?.inputParameters.first(where: { $0.trackID == track.trackID }) {
            let own = AVMutableAudioMix()
            own.inputParameters = [parameters]
            output.audioMix = own
        }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaExportPump.ExportError.invalidSetup }
        reader.add(output)
        if rate == AudioMixdown.sampleRate {
            resampler = nil
        } else {
            guard let made = SoundResampler(from: rate, to: AudioMixdown.sampleRate, channels: channels) else {
                throw MediaExportPump.ExportError.invalidSetup
            }
            resampler = made
        }
        self.output = output
        self.channels = channels
        self.start = start
        self.rate = rate
    }

    /// The next block, in order and never overlapping the one before; nil
    /// after the last one, and when the reader failed (its status says which).
    func next() -> Block? {
        while pending.isEmpty, !hasEnded { read() }
        return pending.isEmpty ? nil : pending.removeFirst()
    }

    /// Reads on without keeping anything: a reader counts as completed only
    /// when its outputs were read to the end.
    func skipTheRest() {
        while !hasEnded, output.copyNextSampleBuffer() != nil {}
        hasEnded = true
        pending = []
    }

    private func read() {
        guard let sample = output.copyNextSampleBuffer() else {
            hasEnded = true
            flush()
            return
        }
        let time = CMTimeConvertScale(CMTimeSubtract(sample.presentationTimeStamp, start), timescale: CMTimeScale(rate), method: .roundHalfAwayFromZero)
        guard let data = sample.dataBuffer, time.isNumeric else { return }
        let frames = CMBlockBufferGetDataLength(data) / (MemoryLayout<Float>.size * channels)
        // Whatever overlaps the previous buffer has been handed out already.
        let first = max(Int(time.value), reached)
        let skipped = first - Int(time.value)
        guard frames > skipped else { return }
        var samples = [Float](repeating: 0, count: (frames - skipped) * channels)
        let status = samples.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(data, atOffset: skipped * channels * MemoryLayout<Float>.size,
                                       dataLength: bytes.count, destination: bytes.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return }
        if first > reached {
            // After a hole, what comes next is a sound of its own.
            flush()
            place = max(place, Int((Double(first) * Double(AudioMixdown.sampleRate) / Double(rate)).rounded()))
        }
        reached = first + frames - skipped
        hand(over: resampler?.add(samples) ?? samples)
    }

    /// Hands over what the resampler still holds back.
    private func flush() {
        if let resampler { hand(over: resampler.finish()) }
    }

    private func hand(over samples: [Float]) {
        guard !samples.isEmpty else { return }
        let end = place + samples.count / channels
        pending.append(Block(start: place, end: end, samples: samples))
        place = end
    }

    // MARK: Rates

    /// The rate to read a track at: its own, if a reader can give that out.
    static func rate(of track: AVAssetTrack) -> Int {
        let rates = (track.formatDescriptions as? [CMAudioFormatDescription] ?? []).map { format in
            // AAC with a halved base layer says its full rate only here.
            CMAudioFormatDescriptionGetRichestDecodableFormat(format)?.pointee.mASBD.mSampleRate
                ?? CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mSampleRate ?? 0
        }
        guard let rate = rates.first, rates.allSatisfy({ $0 == rate }), rate == rate.rounded(), (8_000...192_000).contains(rate) else {
            return AudioMixdown.sampleRate
        }
        return Int(rate)
    }

    /// Whether AVFoundation plays part of a timeline's sound in the wrong
    /// place when it is left to resample it.
    static func isMisplacedByAVFoundation(_ track: AVCompositionTrack) -> Bool {
        guard rate(of: track) != AudioMixdown.sampleRate, let last = track.segments.lastIndex(where: { !$0.isEmpty }) else { return false }
        return track.segments[..<last].contains { $0.isEmpty }
    }
}

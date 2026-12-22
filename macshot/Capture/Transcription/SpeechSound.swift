import AVFoundation

/// A sound someone may speak in: the microphone of a recording, a voice-over.
nonisolated struct SpeechSound: Sendable, Hashable {
    let url: URL
    /// Which of the tracks that a player plays. A take has its microphone first
    /// and the Mac's own sound after it, where a video call or a film speaks along.
    var track = 0
    /// The part of the file that is used; nil for all of it.
    var range: ClosedRange<Double>?
}

/// Why there was nothing to listen to.
enum SpeechSoundError: LocalizedError {
    case noSound, unreadable

    var errorDescription: String? {
        switch self {
        case .noSound: return L("This recording has no audio to transcribe.")
        case .unreadable: return L("The recording's audio could not be read.")
        }
    }
}

/// Reads a sound the way recognizers want it: one channel, from beginning to
/// end without a hole, and never more than a moment of it at a time. Measures on
/// the way how loud each hundredth of a second is (`SpeechAligner.voiced`).
nonisolated final class SpeechSoundReader {
    let sampleRate: Int
    /// Seconds of sound there are to read.
    let duration: Double
    /// Samples handed out so far.
    private(set) var position = 0
    private(set) var levels: [Float] = []

    private let reader: AVAssetReader
    private let source: SoundReader
    private let channels: Int
    private let resampler: SoundResampler?
    private var block: SoundReader.Block?
    /// The frame of `source` that comes next.
    private var reached = 0
    private var hasEnded = false
    // The level being measured.
    private var energy: Float = 0
    private var previous: Float = 0
    private var measured = 0
    private var levelStart = 0
    private var levelEnd: Int

    /// Opens the file for itself, so it never shares a track with the player.
    init(_ sound: SpeechSound, sampleRate: Int) throws {
        let asset = AVURLAsset(url: sound.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = PreparedVideoSource.playedAudioTracks(asset.tracks(withMediaType: .audio), isEnabled: { $0.isEnabled })
        guard tracks.indices.contains(sound.track) else { throw SpeechSoundError.noSound }
        let track = tracks[sound.track], end = track.timeRange.end
        guard end.isNumeric else { throw SpeechSoundError.unreadable }
        let from = max(0, sound.range?.lowerBound ?? 0), to = max(from, min(sound.range?.upperBound ?? .infinity, end.seconds))
        self.sampleRate = sampleRate
        duration = to - from
        levelEnd = sampleRate / Int(SpeechAligner.rate)
        channels = track.formatDescriptions.contains { format in
            (CMAudioFormatDescriptionGetStreamBasicDescription(format as! CMAudioFormatDescription)?.pointee.mChannelsPerFrame ?? 1) > 1
        } ? 2 : 1
        let scale = CMTimeScale(AudioMixdown.sampleRate), start = CMTime(seconds: from, preferredTimescale: scale)
        // What AVFoundation says about it means nothing to anybody.
        guard let reader = try? AVAssetReader(asset: asset),
              let source = try? SoundReader(track: track, channels: channels, from: start, reader: reader) else { throw SpeechSoundError.unreadable }
        (self.reader, self.source) = (reader, source)
        if sound.range != nil { reader.timeRange = CMTimeRange(start: start, duration: CMTime(seconds: duration, preferredTimescale: scale)) }
        if sampleRate == AudioMixdown.sampleRate {
            resampler = nil
        } else {
            guard let made = SoundResampler(from: AudioMixdown.sampleRate, to: sampleRate, channels: 1) else { throw SpeechSoundError.unreadable }
            resampler = made
        }
        guard reader.startReading() else { throw SpeechSoundError.unreadable }
    }

    deinit { if reader.status == .reading { reader.cancelReading() } }

    /// The next samples; nil after the last ones.
    func next() throws -> [Float]? {
        while !hasEnded {
            let samples = autoreleasepool { read() }
            if hasEnded, reader.status == .failed { throw SpeechSoundError.unreadable }
            guard !samples.isEmpty else { continue }
            position += samples.count
            measure(samples)
            return samples
        }
        return nil
    }

    private func read() -> [Float] {
        if block == nil { block = source.next() }
        guard let next = block else {
            hasEnded = true
            return resampler?.finish() ?? []
        }
        // A track that starts late or has a hole is silent there.
        if next.start > reached {
            let silence = min(next.start - reached, AudioMixdown.sampleRate)
            reached += silence
            return convert([Float](repeating: 0, count: silence))
        }
        block = nil
        reached = next.end
        guard channels == 2 else { return convert(next.samples) }
        return convert(stride(from: 0, to: next.samples.count - 1, by: 2).map { (next.samples[$0] + next.samples[$0 + 1]) / 2 })
    }

    private func convert(_ samples: [Float]) -> [Float] { resampler?.add(samples) ?? samples }

    /// Rumble and hum say nothing about a voice: what counts is how much the
    /// sound changes from one sample to the next.
    private func measure(_ samples: [Float]) {
        for sample in samples {
            let change = sample - 0.9 * previous
            energy += change * change
            previous = sample
            measured += 1
            guard measured == levelEnd else { continue }
            levels.append((energy / Float(levelEnd - levelStart)).squareRoot())
            energy = 0
            levelStart = levelEnd
            // Not every rate has a whole number of samples in a hundredth.
            levelEnd = (levels.count + 1) * sampleRate / Int(SpeechAligner.rate)
        }
    }
}

/// Cuts a sound into files that follow each other, for a recognizer that takes
/// nothing else and does badly with long ones.
nonisolated final class SpeechChunks: @unchecked Sendable {
    struct Chunk: Sendable {
        let url: URL
        /// Seconds after the start of the sound.
        let start: Double
        let length: Double
    }

    /// Seconds of sound in all of them.
    var duration: Double { reader.duration }

    private static let sampleRate = 16_000
    private let reader: SpeechSoundReader
    /// In each chunk.
    private let samples: Int
    private let folder: URL
    /// Read, but not written yet.
    private var waiting: [Float] = []
    private var written = 0

    init(_ sound: SpeechSound, length: Double, folder: URL) throws {
        reader = try SpeechSoundReader(sound, sampleRate: Self.sampleRate)
        samples = Int(length * Double(Self.sampleRate))
        self.folder = folder
    }

    /// Writes the next one; nil after the last.
    func next() throws -> Chunk? {
        while waiting.count < samples, let more = try reader.next() { waiting += more }
        // Too short for a word.
        guard waiting.count > Self.sampleRate / 20 else { return nil }
        let part = waiting.prefix(samples)
        let url = folder.appendingPathComponent("chunk-\(written / samples).wav")
        try write(part, to: url)
        let chunk = Chunk(url: url, start: Double(written) / Double(Self.sampleRate), length: Double(part.count) / Double(Self.sampleRate))
        written += part.count
        waiting.removeFirst(part.count)
        return chunk
    }

    private func write(_ part: ArraySlice<Float>, to url: URL) throws {
        // Letting go of the file finishes it.
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.sampleRate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(part.count)),
                  let target = buffer.floatChannelData?[0] else { throw SpeechSoundError.unreadable }
            part.withUnsafeBufferPointer { target.update(from: $0.baseAddress!, count: part.count) }
            buffer.frameLength = AVAudioFrameCount(part.count)
            try file.write(from: buffer)
        }
    }
}

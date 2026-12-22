import AVFoundation

/// Brings a sound from one sample rate to another, block by block and without
/// moving it.
nonisolated final class SoundResampler {
    private let converter: AVAudioConverter
    private let channels: Int

    init?(from source: Int, to target: Int, channels: Int) {
        func format(_ rate: Int) -> AVAudioFormat? {
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: AVAudioChannelCount(channels), interleaved: true)
        }
        guard let input = format(source), let output = format(target), let converter = AVAudioConverter(from: input, to: output) else { return nil }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        // The first frame out belongs to the first one in.
        converter.primeMethod = .normal
        self.converter = converter
        self.channels = channels
    }

    /// What is ready after some more interleaved samples. The filter holds a
    /// little back, which comes with the next ones or with `finish`.
    func add(_ samples: [Float]) -> [Float] {
        let frames = samples.count / channels
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(frames)),
              let target = buffer.floatChannelData?[0] else { return [] }
        samples.withUnsafeBufferPointer { target.update(from: $0.baseAddress!, count: frames * channels) }
        buffer.frameLength = AVAudioFrameCount(frames)
        return convert(buffer)
    }

    /// The rest of the sound. Whatever is added next begins another one.
    func finish() -> [Float] {
        defer { converter.reset() }
        return convert(nil)
    }

    /// Nil: nothing follows.
    private func convert(_ input: AVAudioPCMBuffer?) -> [Float] {
        var waiting = input
        var result: [Float] = []
        while let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 8_192) {
            let status = converter.convert(to: output, error: nil) { _, status in
                if let next = waiting {
                    waiting = nil
                    status.pointee = .haveData
                    return next
                }
                status.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let samples = output.floatChannelData?[0] {
                result.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(output.frameLength) * channels))
            }
            guard status == .haveData, output.frameLength > 0 else { break }
        }
        return result
    }
}

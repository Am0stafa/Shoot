import AVFoundation

/// A sound followed by silence up to the end of the range. A file with
/// nothing but sound is then exactly as long as the edit, even when it ends
/// on a held frame or on a quiet stretch no source covers.
nonisolated final class AudioTail: MediaSampleSource, @unchecked Sendable {
    private static let framesPerBuffer = 8_192
    private let source: any MediaSampleSource
    private let end: CMTime
    /// The end of the last sample handed out.
    private var reached: CMTime
    private var format: CMFormatDescription?
    private var sourceEnded = false

    init(_ source: any MediaSampleSource, timeRange: CMTimeRange) {
        self.source = source
        end = timeRange.end
        reached = timeRange.start
    }

    var readerOutputs: [AVAssetReaderOutput] { source.readerOutputs }

    func copyNextSampleBuffer() -> CMSampleBuffer? {
        if !sourceEnded {
            if let sample = source.copyNextSampleBuffer() {
                format = sample.formatDescription ?? format
                reached = CMTimeAdd(sample.presentationTimeStamp, sample.duration)
                return sample
            }
            sourceEnded = true
        }
        // Without a single sample the format is unknown, and there is no
        // sound to export: the pump reports the empty track.
        guard let format, let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mSampleRate > 0, description.mBytesPerFrame > 0 else { return nil }
        let left = CMTimeConvertScale(CMTimeSubtract(end, reached), timescale: CMTimeScale(description.mSampleRate),
                                      method: .roundTowardPositiveInfinity)
        guard left.isNumeric, left.value > 0 else { return nil }
        let frames = min(Int(left.value), Self.framesPerBuffer)
        guard let silence = Self.silence(frames: frames, bytesPerFrame: Int(description.mBytesPerFrame),
                                         format: format, at: reached) else { return nil }
        reached = CMTimeAdd(reached, CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(description.mSampleRate)))
        return silence
    }

    private static func silence(frames: Int, bytesPerFrame: Int, format: CMFormatDescription, at time: CMTime) -> CMSampleBuffer? {
        let length = frames * bytesPerFrame
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: length, flags: 0,
                                                 blockBufferOut: &block) == kCMBlockBufferNoErr, let block,
              CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
                == kCMBlockBufferNoErr else { return nil }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample)
        return sample
    }
}

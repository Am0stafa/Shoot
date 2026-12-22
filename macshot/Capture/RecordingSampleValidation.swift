import AVFoundation
import ScreenCaptureKit

enum RecordingSampleValidation {
    nonisolated static func isCompleteFrame(_ sample: CMSampleBuffer) -> Bool {
        guard CMSampleBufferIsValid(sample), CMSampleBufferDataIsReady(sample),
              CMSampleBufferGetPresentationTimeStamp(sample).isNumeric,
              sample.imageBuffer != nil,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int else { return false }
        return status == SCFrameStatus.complete.rawValue
    }

    nonisolated static func isValidAudio(_ sample: CMSampleBuffer) -> Bool {
        guard CMSampleBufferIsValid(sample), CMSampleBufferDataIsReady(sample),
              CMSampleBufferGetPresentationTimeStamp(sample).isNumeric,
              CMSampleBufferGetNumSamples(sample) > 0,
              CMSampleBufferGetDuration(sample).isNumeric,
              CMTimeCompare(CMSampleBufferGetDuration(sample), .zero) > 0,
              let description = CMSampleBufferGetFormatDescription(sample),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return false }
        return format.mFormatID == kAudioFormatLinearPCM && format.mSampleRate.isFinite
            && format.mSampleRate > 0 && format.mChannelsPerFrame > 0
    }

    /// Trim PCM at a video-start/pause boundary without stretching an audio
    /// buffer or retaining samples before the writer's session starts.
    nonisolated static func audio(_ sample: CMSampleBuffer, startingAt start: CMTime) -> CMSampleBuffer? {
        guard isValidAudio(sample), start.isNumeric else { return nil }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard CMTimeCompare(pts, start) < 0 else { return sample }
        guard let frame = frameDuration(of: sample) else { return nil }
        let delta = CMTimeConvertScale(CMTimeSubtract(start, pts), timescale: frame.timescale,
                                       method: .roundAwayFromZero)
        let count = CMSampleBufferGetNumSamples(sample)
        let skipped = delta.value / frame.value + (delta.value % frame.value == 0 ? 0 : 1)
        guard skipped >= 0, skipped < Int64(count) else { return nil }
        var result: CMSampleBuffer?
        if CMSampleBufferCopySampleBufferForRange(allocator: kCFAllocatorDefault, sampleBuffer: sample,
            sampleRange: CFRange(location: Int(skipped), length: count - Int(skipped)),
            sampleBufferOut: &result) == noErr {
            return result
        }
        // The range copy rejects non-interleaved PCM (ScreenCaptureKit's
        // system audio), so trim each channel plane explicitly.
        return trimmedPlanarPCM(sample, skipping: Int(skipped), count: count,
            start: CMTimeAdd(pts, CMTimeMultiply(frame, multiplier: Int32(skipped))))
    }

    /// Drops `frames` leading PCM frames and starts the remaining samples
    /// exactly at `presentationTime`. Joins a continuous stream's buffer onto
    /// the audio already written; see `AudioBoundaryPolicy`.
    nonisolated static func audio(_ sample: CMSampleBuffer, droppingLeadingFrames frames: Int,
                                  presentationTime: CMTime) -> CMSampleBuffer? {
        guard isValidAudio(sample), presentationTime.isNumeric, frames >= 0 else { return nil }
        guard frames > 0 else { return SampleBufferTiming.retimed(sample, to: presentationTime) }
        let count = CMSampleBufferGetNumSamples(sample)
        guard frames < count else { return nil }
        var result: CMSampleBuffer?
        if CMSampleBufferCopySampleBufferForRange(allocator: kCFAllocatorDefault, sampleBuffer: sample,
            sampleRange: CFRange(location: frames, length: count - frames),
            sampleBufferOut: &result) == noErr, let result {
            return SampleBufferTiming.retimed(result, to: presentationTime)
        }
        return trimmedPlanarPCM(sample, skipping: frames, count: count, start: presentationTime)
    }

    /// The last PCM frame of `sample`, to be written once more at `time`.
    nonisolated static func lastFrame(of sample: CMSampleBuffer, at time: CMTime) -> CMSampleBuffer? {
        audio(sample, droppingLeadingFrames: CMSampleBufferGetNumSamples(sample) - 1, presentationTime: time)
    }

    /// Copies PCM into memory the recorder owns, keeping format and timing.
    /// Capture sources hand out buffers from small fixed pools: ScreenCaptureKit
    /// stops delivering system audio for the rest of the take once the app
    /// holds too many of its buffers (queued pre-roll, the writer's
    /// interleaving), so nothing downstream may retain the originals.
    nonisolated static func ownedCopy(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let count = CMSampleBufferGetNumSamples(sample)
        var listSize = 0
        guard count > 0, CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample,
            bufferListSizeNeededOut: &listSize, bufferListOut: nil, bufferListSize: 0, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil) == noErr, listSize > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil,
            bufferListOut: list, bufferListSize: listSize, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &block) == noErr else { return nil }
        var copy: CMSampleBuffer?
        guard CMAudioSampleBufferCreateWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: nil,
            dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
            sampleCount: count, presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sample),
            packetDescriptions: nil, sampleBufferOut: &copy) == noErr, let copy,
              // Copies the bytes into a new block owned by `copy`.
              CMSampleBufferSetDataBufferFromAudioBufferList(copy, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: UnsafePointer(list)) == noErr
        else { return nil }
        withExtendedLifetime(block) {}
        return copy
    }

    /// Format and timing summary for diagnostics (no audio content).
    nonisolated static func describe(_ sample: CMSampleBuffer) -> String {
        var parts = ["samples=\(CMSampleBufferGetNumSamples(sample))",
                     "duration=\(CMSampleBufferGetDuration(sample).seconds)",
                     "totalSize=\(CMSampleBufferGetTotalSampleSize(sample))"]
        if let description = CMSampleBufferGetFormatDescription(sample),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
            parts.append("rate=\(asbd.mSampleRate) ch=\(asbd.mChannelsPerFrame) bpf=\(asbd.mBytesPerFrame) fpp=\(asbd.mFramesPerPacket) flags=\(String(asbd.mFormatFlags, radix: 16))")
        }
        var entries = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &entries)
        var timing = CMSampleTimingInfo()
        if CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr {
            parts.append("timingEntries=\(entries) entryDuration=\(timing.duration.seconds)")
        }
        return parts.joined(separator: " ")
    }

    /// One PCM frame: 1/sample rate. Taken from the format, not the timing
    /// entry, which capture sources don't all fill the same way.
    nonisolated static func frameDuration(of sample: CMSampleBuffer) -> CMTime? {
        if let description = CMSampleBufferGetFormatDescription(sample),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
           asbd.mFormatID == kAudioFormatLinearPCM, asbd.mFramesPerPacket <= 1,
           asbd.mSampleRate.isFinite, asbd.mSampleRate >= 1, asbd.mSampleRate <= 1_000_000,
           asbd.mSampleRate.rounded() == asbd.mSampleRate {
            return CMTime(value: 1, timescale: CMTimeScale(asbd.mSampleRate))
        }
        var timing = CMSampleTimingInfo()
        guard CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr,
              timing.duration.isNumeric, timing.duration.value > 0 else { return nil }
        return timing.duration
    }

    nonisolated private static func trimmedPlanarPCM(_ sample: CMSampleBuffer, skipping skipped: Int,
                                                     count: Int, start: CMTime) -> CMSampleBuffer? {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mBytesPerFrame > 0 else { return nil }
        let bytesPerFrame = Int(asbd.mBytesPerFrame)
        let remaining = count - skipped
        var listSize = 0
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: &listSize,
            bufferListOut: nil, bufferListSize: 0, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: 0, blockBufferOut: nil) == noErr, listSize > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let listPointer = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil,
            bufferListOut: listPointer, bufferListSize: listSize, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &block) == noErr else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(listPointer)
        for index in buffers.indices {
            guard let data = buffers[index].mData,
                  Int(buffers[index].mDataByteSize) >= count * bytesPerFrame else { return nil }
            buffers[index].mData = data.advanced(by: skipped * bytesPerFrame)
            buffers[index].mDataByteSize = UInt32(remaining * bytesPerFrame)
        }
        var trimmed: CMSampleBuffer?
        guard CMAudioSampleBufferCreateWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: nil,
            dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
            sampleCount: remaining, presentationTimeStamp: start, packetDescriptions: nil,
            sampleBufferOut: &trimmed) == noErr, let trimmed,
              CMSampleBufferSetDataBufferFromAudioBufferList(trimmed, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0,
                bufferList: UnsafePointer(listPointer)) == noErr else { return nil }
        withExtendedLifetime(block) {}
        return trimmed
    }
}

/// How the next buffer of a capture stream joins the audio already written.
///
/// A capture clock drifts against its own sample count, and converting each
/// microphone buffer to host time jitters its timestamp by a fraction of a
/// sample, so most buffers start slightly before the previous one ended.
/// Trimming each such overlap up to a whole frame cut a sample out of nearly
/// every buffer: about 50 waveform steps a second, heard as buzzing in
/// narration (#18). A continuous stream instead loses only the whole frames
/// it overlaps, and the remainder (under one frame) moves onto the boundary.
/// Jitter then costs no samples, and drift costs one frame at its true rate.
/// Larger overlaps are real discontinuities (session start, a resume,
/// delayed delivery) and keep the start-boundary trim.
nonisolated enum AudioBoundaryPolicy {
    enum Decision: Equatable, Sendable {
        /// Starts at or after the boundary: append unchanged.
        case append
        /// Ends at or before the boundary: nothing new to write.
        case drop
        /// Drop this many leading frames and start the rest at the boundary.
        case join(trimFrames: Int)
        /// A discontinuity: trim everything before the boundary, rounding up
        /// to whole frames (`RecordingSampleValidation.audio(_:startingAt:)`).
        case trimToBoundary
    }

    /// Overlaps shorter than this, in a continuous stream, are clock jitter
    /// and drift rather than a pause, a stop or pre-roll.
    static let continuityTolerance = CMTime(value: 20, timescale: 1000)

    /// How far a continuous stream may run behind its clock before a frame of
    /// each buffer is written twice to catch up. A clock that runs slow leaves
    /// gaps of a fraction of a frame, which AVFoundation closes: at 50 parts
    /// per million the sound of an hour ended 180 ms early.
    static let slowClockTolerance = CMTime(value: 5, timescale: 1000)

    /// - Parameters:
    ///   - continuous: The boundary is the end of this stream's previous
    ///     buffer, not the session start or the first buffer after a resume.
    static func decision(presentationTime pts: CMTime, duration: CMTime, frameDuration frame: CMTime,
                         boundary: CMTime, continuous: Bool) -> Decision {
        guard pts.isNumeric, boundary.isNumeric, CMTimeCompare(pts, boundary) < 0 else { return .append }
        guard duration.isNumeric, CMTimeCompare(CMTimeAdd(pts, duration), boundary) > 0 else { return .drop }
        let overlap = CMTimeSubtract(boundary, pts)
        guard continuous, CMTimeCompare(overlap, continuityTolerance) < 0,
              frame.isNumeric, frame.value > 0, frame.timescale > 0 else { return .trimToBoundary }
        // Whole frames only: the floor, never rounded up.
        let scaled = CMTimeConvertScale(overlap, timescale: frame.timescale, method: .roundTowardZero)
        return .join(trimFrames: Int(scaled.value / frame.value))
    }
}

/// Small queue used only until video starts, or while AAC applies backpressure.
/// Bounded by audio duration and buffer count, both independent of the
/// recording length. Duration, not the byte size a buffer reports, is the
/// bound: ScreenCaptureKit's non-interleaved buffers can report sizes that say
/// nothing about how much audio is actually waiting.
struct RecordingAudioQueue: @unchecked Sendable {
    // CoreMedia has not annotated CMSampleBuffer as Sendable. Ownership of
    // this value stays on MP4WriterSession.queue; retained buffers are read-only.
    nonisolated(unsafe) private var storage: [CMSampleBuffer] = []
    private var head = 0
    private(set) var bufferedSeconds: Double = 0
    let maximumSeconds: Double
    let maximumBuffers: Int

    nonisolated init(maximumSeconds: Double = 10, maximumBuffers: Int = 4096) {
        self.maximumSeconds = maximumSeconds
        self.maximumBuffers = maximumBuffers
    }

    nonisolated var count: Int { storage.count - head }
    nonisolated var isEmpty: Bool { count == 0 }
    nonisolated var first: CMSampleBuffer? { isEmpty ? nil : storage[head] }

    /// Returns false if retaining this sample would exceed the bound. Before
    /// video starts the caller may evict old pre-roll; during recording it must
    /// report overload rather than silently dropping audio.
    nonisolated mutating func append(_ sample: CMSampleBuffer) -> Bool {
        let seconds = Self.seconds(of: sample)
        guard seconds > 0, bufferedSeconds + seconds <= maximumSeconds, count < maximumBuffers else { return false }
        storage.append(sample)
        bufferedSeconds += seconds
        return true
    }

    @discardableResult
    nonisolated mutating func removeFirst() -> CMSampleBuffer? {
        guard !isEmpty else { return nil }
        let sample = storage[head]
        head += 1
        bufferedSeconds = isEmpty ? 0 : max(0, bufferedSeconds - Self.seconds(of: sample))
        // Compact occasionally so removal stays O(1) amortized.
        if head >= 256, head * 2 >= storage.count {
            storage.removeFirst(head)
            head = 0
        }
        return sample
    }

    /// Drops leading samples that end at or before `time`.
    nonisolated mutating func removeSamples(endingBefore time: CMTime) {
        while let sample = first,
              CMTimeCompare(CMTimeAdd(sample.presentationTimeStamp, sample.duration), time) <= 0 {
            removeFirst()
        }
    }

    nonisolated mutating func removeAll() {
        storage.removeAll(keepingCapacity: false)
        head = 0
        bufferedSeconds = 0
    }

    nonisolated private static func seconds(of sample: CMSampleBuffer) -> Double {
        let seconds = CMSampleBufferGetDuration(sample).seconds
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }
}

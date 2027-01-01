import AVFoundation
import XCTest

/// The microphone of a running take: how loud it is, and when the presenter
/// is told that nothing is heard.
@MainActor
final class MicLevelDetectorTests: XCTestCase {

    // MARK: - The level

    func testFloatAndInt16SamplesAreMeasuredInDecibelsBelowFullScale() throws {
        // A sine at half of full scale peaks at -6 dB and averages 3 dB less.
        let samples = 48_000 / 10
        let float = try RecordingMediaFixture.audio(samples: samples, pts: .zero, frequency: 440, amplitude: 0.5)
        let wave = (0..<samples).map { Int16(sin(2 * .pi * 440 * Double($0) / 48_000) * 16_384) }
        for (name, sample) in [("float", float), ("int16", try pcm(wave, channels: 1))] {
            let level = try XCTUnwrap(AudioLevel(sample), name)
            XCTAssertEqual(level.peak, -6.02, accuracy: 0.05, name)
            XCTAssertEqual(level.rms, -9.03, accuracy: 0.05, name)
        }
    }

    /// Whichever channel the voice is on, and however the channels are laid
    /// out: some devices deliver one after the other.
    func testEveryChannelCounts() throws {
        let right: [Int16] = (0..<512).flatMap { _ in [0, 8_192] as [Int16] }
        XCTAssertEqual(try XCTUnwrap(AudioLevel(pcm(right, channels: 2))).peak, -12.04, accuracy: 0.05)

        let frames = 512
        let planar = try RecordingMediaFixture.planarAudio(frames: frames, pts: .zero, firstValue: 1_000_000 - frames)
        let level = try XCTUnwrap(AudioLevel(planar))
        XCTAssertEqual(level.peak, 0, accuracy: 0.01)
        XCTAssertEqual(level.rms, 0, accuracy: 0.01)
    }

    func testAudioSplitOverSeveralMemoryBlocksIsReadToTheEnd() throws {
        let quiet = try RecordingMediaFixture.audio(samples: 256, pts: .zero, amplitude: 0)
        let loud = try RecordingMediaFixture.audio(samples: 256, pts: .zero, frequency: 3_000, amplitude: 1)
        var joined: CMBlockBuffer?
        XCTAssertEqual(CMBlockBufferCreateEmpty(allocator: nil, capacity: 2, flags: 0, blockBufferOut: &joined), noErr)
        let data = try XCTUnwrap(joined)
        for part in [quiet, loud] {
            let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(part))
            XCTAssertEqual(CMBlockBufferAppendBufferReference(data, targetBBuf: block, offsetToData: 0,
                                                              dataLength: 0, flags: 0), noErr)
        }
        XCTAssertFalse(CMBlockBufferIsRangeContiguous(data, atOffset: 0, length: 0))
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: data, formatDescription: try XCTUnwrap(CMSampleBufferGetFormatDescription(loud)),
            sampleCount: 512, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample), noErr)
        let level = try XCTUnwrap(AudioLevel(XCTUnwrap(sample)))
        XCTAssertEqual(level.peak, 0, accuracy: 0.1)
        XCTAssertEqual(level.rms, -6.02, accuracy: 0.1, "half of it is silent")
    }

    func testSilenceIsTheFloorAndBrokenSamplesAreNoLevel() throws {
        let silent = try RecordingMediaFixture.audio(pts: .zero, amplitude: 0)
        XCTAssertEqual(AudioLevel(silent), AudioLevel())
        XCTAssertNil(try AudioLevel(RecordingMediaFixture.audio(pts: .zero, amplitude: .nan)))
        XCTAssertNil(try AudioLevel(RecordingMediaFixture.audio(pts: .zero, amplitude: .infinity)))
    }

    /// Measuring must never change what is recorded.
    func testMeasuringLeavesTheSamplesAlone() throws {
        let sample = try RecordingMediaFixture.audio(pts: .zero, amplitude: 0.3)
        let before = try bytes(of: sample)
        let meter = MicrophoneLevelMeter()
        meter.measure(sample)
        XCTAssertNotNil(meter.takeLoudest())
        XCTAssertEqual(try bytes(of: sample), before)
    }

    // MARK: - Ten looks a second

    func testALookGetsTheLoudestOfWhatCameInSinceTheLastOne() throws {
        let meter = MicrophoneLevelMeter()
        XCTAssertNil(meter.takeLoudest(), "nothing came in yet")
        for amplitude in [0.01, 0.5, 0.02] {
            meter.measure(try RecordingMediaFixture.audio(samples: 4_800, pts: .zero, amplitude: amplitude))
        }
        XCTAssertEqual(try XCTUnwrap(meter.takeLoudest()).peak, -6.02, accuracy: 0.05)
        XCTAssertNil(meter.takeLoudest(), "one loud moment is shown once")
        meter.measure(try RecordingMediaFixture.audio(samples: 4_800, pts: .zero, amplitude: 0.01))
        XCTAssertEqual(try XCTUnwrap(meter.takeLoudest()).peak, -40, accuracy: 0.05)
    }

    // MARK: - Silence

    /// A take whose microphone is looked at ten times a second. Paused time
    /// passes for the clock on the wall, not for the take.
    private final class Take {
        var clock = RecordingClock()
        var now: TimeInterval = 1_000
        var amplitude = 0.0
        /// No audio arrives at all: the device stalled.
        var delivers = true
        private(set) var states: [MicrophoneState] = []
        private(set) lazy var watch = MicrophoneWatch(
            recordedSeconds: { [unowned self] in self.clock.elapsed(at: self.now) },
            onChange: { [unowned self] in self.states.append($0) })

        init() { clock.start(at: now) }

        var isSilent: Bool { states.last?.isSilent ?? false }

        func run(_ seconds: TimeInterval) throws {
            for _ in 0..<Int((seconds * 10).rounded()) {
                now += 0.1
                if delivers {
                    watch.meter.measure(try RecordingMediaFixture.audio(samples: 480, pts: .zero, amplitude: amplitude))
                }
                watch.look()
            }
        }
    }

    func testATakeThatStartsInSilenceWarnsAfterSixSeconds() throws {
        let take = Take()
        try take.run(5.8)
        XCTAssertFalse(take.isSilent)
        try take.run(0.4)
        XCTAssertTrue(take.isSilent)
        XCTAssertTrue(take.watch.heardNothing)
    }

    func testSilenceInTheMiddleOfATakeWarnsAfterTwentySeconds() throws {
        let take = Take()
        take.amplitude = 0.1
        try take.run(3)
        take.amplitude = 0
        try take.run(19.8)
        XCTAssertFalse(take.isSilent, "a presenter may stop talking for a while")
        try take.run(0.4)
        XCTAssertTrue(take.isSilent)
        XCTAssertFalse(take.watch.heardNothing, "the narration before it was recorded")
    }

    func testSoundTakesTheWarningBackAndTheWaitStartsOver() throws {
        let take = Take()
        try take.run(8)
        XCTAssertTrue(take.isSilent)
        take.amplitude = 0.1
        try take.run(0.1)
        XCTAssertFalse(take.isSilent)
        XCTAssertFalse(take.watch.heardNothing)
        take.amplitude = 0
        try take.run(19.8)
        XCTAssertFalse(take.isSilent)
    }

    func testPausedTimeNeverCounts() throws {
        let take = Take()
        try take.run(4)
        take.clock.pause(at: take.now)
        try take.run(300)
        XCTAssertFalse(take.isSilent, "nobody has to speak while the take is paused")
        take.clock.resume(at: take.now)
        try take.run(1.8)
        XCTAssertFalse(take.isSilent)
        try take.run(0.4)
        XCTAssertTrue(take.isSilent)
    }

    /// Room noise and a muted microphone look the same to a presenter who
    /// expects to be heard, and so does a device that stops delivering.
    func testNoiseBelowMinus50DecibelsAndNoAudioAtAllAreSilence() throws {
        let noisy = Take()
        noisy.amplitude = 0.003  // -50.5 dB
        try noisy.run(7)
        XCTAssertTrue(noisy.isSilent)
        let quietVoice = Take()
        quietVoice.amplitude = 0.0033  // -49.6 dB
        try quietVoice.run(7)
        XCTAssertFalse(quietVoice.isSilent)
        let stalled = Take()
        stalled.delivers = false
        try stalled.run(7)
        XCTAssertTrue(stalled.isSilent)
    }

    func testTheMeterRunsFromAQuietRoomToFullScale() {
        XCTAssertEqual(MicrophoneState(nil, isSilent: false).level, 0)
        XCTAssertEqual(MicrophoneState(AudioLevel(peak: -60, rms: -70), isSilent: false).level, 0)
        XCTAssertEqual(MicrophoneState(AudioLevel(peak: -10, rms: -30), isSilent: false).level, 0.5, accuracy: 0.001)
        XCTAssertEqual(MicrophoneState(AudioLevel(peak: 3, rms: 0), isSilent: false).level, 1)
    }

    // MARK: - Samples

    private func bytes(of sample: CMSampleBuffer) throws -> Data {
        let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
        var data = Data(count: CMBlockBufferGetDataLength(block))
        let count = data.count
        data.withUnsafeMutableBytes {
            XCTAssertEqual(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!), noErr)
        }
        return data
    }

    /// Interleaved 16-bit audio.
    private func pcm(_ samples: [Int16], channels: Int) throws -> CMSampleBuffer {
        let frameSize = UInt32(channels * 2)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: frameSize, mFramesPerPacket: 1, mBytesPerFrame: frameSize,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        XCTAssertEqual(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format), noErr)
        var block: CMBlockBuffer?
        let length = samples.count * 2
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: length, flags: 0,
            blockBufferOut: &block), noErr)
        let data = try XCTUnwrap(block)
        samples.withUnsafeBytes {
            XCTAssertEqual(CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: data,
                offsetIntoDestination: 0, dataLength: length), noErr)
        }
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: data, formatDescription: try XCTUnwrap(format),
            sampleCount: samples.count / channels, presentationTimeStamp: .zero,
            packetDescriptions: nil, sampleBufferOut: &sample), noErr)
        return try XCTUnwrap(sample)
    }
}

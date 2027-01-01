import AppKit
import AVFoundation
import ScreenCaptureKit
import XCTest

enum RecordingMediaFixture {
    static func mixedMovie(in directory: URL, size: CGSize = CGSize(width: 64, height: 64), frameCount: Int = 60,
                           codec: VideoCodec = .h264, amplitude: Double = 0.3,
                           pixelsForFrame: ((Int) throws -> CVPixelBuffer)? = nil) async throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        let queue = DispatchQueue(label: "macshot.tests.mix-source")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: Int(size.width), height: Int(size.height), fps: 30,
                                               codec: codec, recordSystemAudio: true, recordMicAudio: true)
        let defaultPixels = try RecordingMediaFixture.pixels(width: Int(size.width), height: Int(size.height))
        for tick in 0..<frameCount { // 30 fps, 48 kHz; distinct tones identify each track
            let pixels = try pixelsForFrame?(tick) ?? defaultPixels
            let time = CMTime(value: Int64(4_800_000 + tick * 1600), timescale: 48_000)
            let mic = try RecordingMediaFixture.audio(samples: 1600, pts: time,
                frequency: 440, phaseSample: tick * 1600, amplitude: amplitude)
            let system = try RecordingMediaFixture.audio(samples: 1600, pts: time,
                frequency: 880, phaseSample: tick * 1600, amplitude: amplitude, rightFrequency: 1320)
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !queue.sync(execute: { writer.handleFrame(pixelBuffer: pixels, presentationTime: time) }) {
                if ProcessInfo.processInfo.systemUptime > deadline { throw CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            queue.sync { writer.handleMicSample(mic); writer.handleSystemAudioSample(system) }
        }
        writer.requestStop(atSourceTime: CMTime(value: Int64(3000 + frameCount), timescale: 30))
        try await writer.finish()
        return url
    }

    /// Virtual machines, such as the ones CI runs in, have none.
    static func skipWithoutHEVCEncoder() throws {
        try XCTSkipUnless(RecordingVideoFormat.hasHardwareHEVCEncoder(width: 64, height: 64), "This Mac has no HEVC encoder")
    }

    static func pixels(red: UInt8 = 40, green: UInt8 = 170, width: Int = 64, height: Int = 64) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &result), kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * stride + 4 * x
                base[i] = 20; base[i + 1] = green; base[i + 2] = red; base[i + 3] = 255
            }
        }
        return buffer
    }

    /// ScreenCaptureKit system audio: non-interleaved stereo Float32 built from
    /// an AudioBufferList. Frame i holds i (left) and -i (right) so trims can be checked.
    static func planarAudio(frames: Int, pts: CMTime, firstValue: Int = 0) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
            mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        XCTAssertEqual(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format), noErr)
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil, dataBuffer: nil,
            dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: try XCTUnwrap(format),
            sampleCount: frames, presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample), noErr)
        let buffer = try XCTUnwrap(sample)
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        var planes: [UnsafeMutablePointer<Float>] = []
        for channel in 0..<2 {
            let plane = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            for frame in 0..<frames {
                let value = Float(firstValue + frame) / 1_000_000
                plane[frame] = channel == 0 ? value : -value
            }
            planes.append(plane)
            list[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: plane)
        }
        defer { planes.forEach { $0.deallocate() } }
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, bufferList: list.unsafePointer), noErr)
        return buffer
    }

    static func planarChannels(_ sample: CMSampleBuffer) throws -> [[Float]] {
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        var block: CMBlockBuffer?
        XCTAssertEqual(CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil,
            bufferListOut: list.unsafeMutablePointer, bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: 2),
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &block), noErr)
        return try list.map { buffer in
            let data = try XCTUnwrap(buffer.mData).assumingMemoryBound(to: Float.self)
            return Array(UnsafeBufferPointer(start: data, count: Int(buffer.mDataByteSize) / 4))
        }
    }

    static func audio(samples: Int = 1024, rate: Int32 = 48_000, pts: CMTime,
                      frequency: Double = 440, phaseSample: Int = 0, amplitude: Double = 0.1,
                      rightFrequency: Double? = nil) throws -> CMSampleBuffer {
        let channels = rightFrequency == nil ? 1 : 2
        let bytesPerFrame = channels * MemoryLayout<Float>.size
        var asbd = AudioStreamBasicDescription(mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(bytesPerFrame), mFramesPerPacket: 1, mBytesPerFrame: UInt32(bytesPerFrame),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        XCTAssertEqual(CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd,
            layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &format), noErr)
        var block: CMBlockBuffer?
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
            memoryBlock: nil, blockLength: samples * bytesPerFrame, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: samples * bytesPerFrame,
            flags: 0, blockBufferOut: &block), noErr)
        let data = try XCTUnwrap(block)
        var pcm = [Float](repeating: 0, count: samples * channels)
        for frame in 0..<samples {
            let time = Double(frame + phaseSample) / Double(rate)
            pcm[frame * channels] = Float(sin(2 * .pi * frequency * time) * amplitude)
            if let rightFrequency = rightFrequency {
                pcm[frame * channels + 1] = Float(sin(2 * .pi * rightFrequency * time) * amplitude)
            }
        }
        pcm.withUnsafeBytes { bytes in
            XCTAssertEqual(CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: data,
                offsetIntoDestination: 0, dataLength: bytes.count), noErr)
        }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate),
            presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var size = bytesPerFrame
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: data,
            formatDescription: format, sampleCount: samples, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample), noErr)
        return try XCTUnwrap(sample)
    }
}

final class RecordingSampleValidationTests: XCTestCase {
    func testOnlyCompleteScreenFramesAreAccepted() throws {
        let buffer = try RecordingMediaFixture.pixels()
        var format: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
            imageBuffer: buffer, formatDescriptionOut: &format), noErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var output: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
            imageBuffer: buffer, formatDescription: try XCTUnwrap(format),
            sampleTiming: &timing, sampleBufferOut: &output), noErr)
        let sample = try XCTUnwrap(output)
        XCTAssertFalse(RecordingSampleValidation.isCompleteFrame(sample))
        let attachments = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true)
            as? [NSMutableDictionary])
        for status in [SCFrameStatus.complete, .idle, .blank, .suspended, .started, .stopped] {
            attachments[0][SCStreamFrameInfo.status.rawValue] = status.rawValue
            XCTAssertEqual(RecordingSampleValidation.isCompleteFrame(sample), status == .complete)
        }
        CMSampleBufferInvalidate(sample)
        XCTAssertFalse(RecordingSampleValidation.isCompleteFrame(sample))
    }

    func testAudioBoundaryTrimmingPreservesSampleDurationAndPCM() throws {
        for rate: Int32 in [44_100, 48_000] {
            let sample = try RecordingMediaFixture.audio(samples: 1024, rate: rate,
                                                        pts: CMTime(value: 100 * Int64(rate), timescale: rate))
            let boundary = CMTime(value: 100 * Int64(rate) + 123, timescale: rate)
            let clipped = try XCTUnwrap(RecordingSampleValidation.audio(sample, startingAt: boundary))
            XCTAssertEqual(CMSampleBufferGetNumSamples(clipped), 901)
            XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(clipped), boundary)
            XCTAssertEqual(CMSampleBufferGetDuration(clipped), CMTime(value: 901, timescale: rate))
            var expected = [UInt8](repeating: 0, count: 901 * 4)
            var actual = expected
            CMBlockBufferCopyDataBytes(try XCTUnwrap(sample.dataBuffer), atOffset: 123 * 4,
                                      dataLength: expected.count, destination: &expected)
            CMBlockBufferCopyDataBytes(try XCTUnwrap(clipped.dataBuffer), atOffset: 0,
                                      dataLength: actual.count, destination: &actual)
            XCTAssertEqual(actual, expected)
            XCTAssertNil(RecordingSampleValidation.audio(sample, startingAt:
                CMTimeAdd(sample.presentationTimeStamp, sample.duration)))
        }
    }

    func testOwnedCopyKeepsPCMAndTimingWithoutSharingTheCaptureBuffer() throws {
        let pts = CMTime(value: 96_000, timescale: 48_000)
        for sample in [try RecordingMediaFixture.planarAudio(frames: 1024, pts: pts, firstValue: 3),
                       try RecordingMediaFixture.audio(samples: 1024, pts: pts, rightFrequency: 660)] {
            let copy = try XCTUnwrap(RecordingSampleValidation.ownedCopy(sample))
            XCTAssertEqual(copy.numSamples, sample.numSamples)
            XCTAssertEqual(copy.presentationTimeStamp, pts)
            XCTAssertEqual(copy.duration, sample.duration)
            XCTAssertTrue(CMFormatDescriptionEqual(try XCTUnwrap(copy.formatDescription),
                                                   otherFormatDescription: try XCTUnwrap(sample.formatDescription)))
            XCTAssertFalse(copy.dataBuffer === sample.dataBuffer, "the capture buffer must be released")
            var original = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(try XCTUnwrap(sample.dataBuffer)))
            var copied = [UInt8](repeating: 1, count: CMBlockBufferGetDataLength(try XCTUnwrap(copy.dataBuffer)))
            XCTAssertEqual(original.count, copied.count)
            CMBlockBufferCopyDataBytes(try XCTUnwrap(sample.dataBuffer), atOffset: 0, dataLength: original.count, destination: &original)
            CMBlockBufferCopyDataBytes(try XCTUnwrap(copy.dataBuffer), atOffset: 0, dataLength: copied.count, destination: &copied)
            XCTAssertEqual(original, copied)
        }
    }

    func testBoundaryTrimKeepsTheExactTailOfNonInterleavedAudio() throws {
        let pts = CMTime(value: 48_000, timescale: 48_000)
        let sample = try RecordingMediaFixture.planarAudio(frames: 1024, pts: pts, firstValue: 7)
        let start = CMTimeAdd(pts, CMTime(value: 400, timescale: 48_000))
        let trimmed = try XCTUnwrap(RecordingSampleValidation.audio(sample, startingAt: start),
                                    "planar audio straddling the first frame must be trimmed, not dropped")
        XCTAssertEqual(trimmed.numSamples, 624)
        XCTAssertEqual(trimmed.presentationTimeStamp, start)
        let channels = try RecordingMediaFixture.planarChannels(trimmed)
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels[0].count, 624)
        XCTAssertEqual(channels[0].first, Float(7 + 400) / 1_000_000)
        XCTAssertEqual(channels[0].last, Float(7 + 1023) / 1_000_000)
        XCTAssertEqual(channels[1].first, -Float(7 + 400) / 1_000_000)
    }

    func testAudioBufferBoundsDoNotGrowWithInputDuration() throws {
        let sample = try RecordingMediaFixture.audio(samples: 480, pts: .zero) // 10 ms
        var queue = RecordingAudioQueue(maximumSeconds: 0.08, maximumBuffers: 100)
        for _ in 0..<100_000 {
            if !queue.append(sample) { queue.removeFirst(); XCTAssertTrue(queue.append(sample)) }
        }
        XCTAssertEqual(queue.count, 8)
        XCTAssertEqual(queue.bufferedSeconds, 0.08, accuracy: 0.0001)
        queue.removeAll()
        XCTAssertEqual(queue.bufferedSeconds, 0)
        XCTAssertTrue(queue.isEmpty)
    }

    func testAudioQueueCountsDurationNotReportedBytes() throws {
        // A large buffer is still only 21 ms of audio; bytes must not refuse it.
        let big = try RecordingMediaFixture.audio(samples: 1024, pts: .zero, rightFrequency: 660)
        var queue = RecordingAudioQueue()
        for _ in 0..<400 { XCTAssertTrue(queue.append(big)) }
        XCTAssertEqual(queue.bufferedSeconds, 400 * 1024 / 48_000, accuracy: 0.001)
    }

    func testAudioQueueDropsPreRollThatEndsBeforeTheFirstFrame() throws {
        var queue = RecordingAudioQueue()
        for index in 0..<10 {
            XCTAssertTrue(queue.append(try RecordingMediaFixture.audio(samples: 480,
                pts: CMTime(value: Int64(index * 480), timescale: 48_000))))
        }
        queue.removeSamples(endingBefore: CMTime(value: 2_400, timescale: 48_000)) // 50 ms
        XCTAssertEqual(queue.count, 5)
        XCTAssertEqual(queue.first?.presentationTimeStamp, CMTime(value: 2_400, timescale: 48_000))
    }
}

class RecordingWriterTests: XCTestCase {
    /// `HEVCRecordingWriterTests` runs all of these once more.
    var codec: VideoCodec { .h264 }
    private var directory: URL!
    private let queue = DispatchQueue(label: "macshot.tests.writer")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func makeWriter(audio: Bool = false) throws -> (MP4WriterSession, URL) {
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        return (try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
                    recordSystemAudio: audio, recordMicAudio: audio), url)
    }

    private func append(_ writer: MP4WriterSession, time: Double, buffer: CVPixelBuffer) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !queue.sync(execute: { writer.handleFrame(pixelBuffer: buffer,
                              presentationTime: CMTime(seconds: time, preferredTimescale: 48_000)) }) {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                XCTFail("Writer did not accept frame"); throw CocoaError(.fileWriteUnknown)
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    private func decodedTimes(_ url: URL) throws -> [Double] {
        let asset = AVAsset(url: url)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            XCTAssertNotNil(sample.imageBuffer)
            times.append(sample.presentationTimeStamp.seconds)
        }
        XCTAssertEqual(reader.status, .completed, "\(String(describing: reader.error))")
        return times
    }

    func testStaticTailProducesDecodableVideoThroughStopTimeIncludingEightHourTimestamps() async throws {
        for duration in [3.0, 8 * 3600.0] {
            let (writer, url) = try makeWriter()
            let buffer = try RecordingMediaFixture.pixels()
            try await append(writer, time: 100, buffer: buffer)
            try await append(writer, time: 100.1, buffer: buffer)
            writer.requestStop(atSourceTime: CMTime(seconds: 100 + duration, preferredTimescale: 48_000))
            try await writer.finish()
            let asset = AVAsset(url: url)
            XCTAssertEqual(VideoFrameCadence.declaredDuration(in: asset.metadata), CMTime(value: 1, timescale: 30))
            XCTAssertEqual(asset.duration.seconds, duration, accuracy: 1.0 / 30)
            let times = try decodedTimes(url)
            XCTAssertEqual(times.count, 3)
            XCTAssertEqual(try XCTUnwrap(times.first), 0, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(times.last), duration - 1.0 / 30, accuracy: 0.001)
        }
    }

    func testPauseRemovesGapAndStopWhilePausedDoesNotExtendThePause() async throws {
        let (writer, url) = try makeWriter()
        let buffer = try RecordingMediaFixture.pixels()
        try await append(writer, time: 100, buffer: buffer)
        writer.pause(atSourceTime: CMTime(seconds: 100.5, preferredTimescale: 48_000))
        XCTAssertFalse(queue.sync { writer.handleFrame(pixelBuffer: buffer, presentationTime: CMTime(value: 200, timescale: 1)) })
        writer.resume(addingPausedDuration: 3600)
        try await append(writer, time: 3701, buffer: buffer)
        writer.pause(atSourceTime: CMTime(value: 3702, timescale: 1))
        writer.requestStop(atSourceTime: CMTime(value: 7300, timescale: 1))
        try await writer.finish()
        XCTAssertEqual(AVAsset(url: url).duration.seconds, 2, accuracy: 1.0 / 30)
        XCTAssertEqual(try decodedTimes(url)[1], 1, accuracy: 0.001)
    }

    func testFinishingBeforeFirstFrameFailsConsistentlyAndDoesNotHang() async throws {
        let (writer, url) = try makeWriter(audio: true)
        let sample = try RecordingMediaFixture.audio(pts: .zero)
        queue.sync { for _ in 0..<10_000 { writer.handleMicSample(sample) } }
        writer.requestStop(atSourceTime: CMTime(value: 10, timescale: 1))
        for _ in 0..<2 {
            do { try await writer.finish(); XCTFail("Empty recording must not succeed") }
            catch { XCTAssertTrue(error is MP4WriterSession.WriterError) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "a take without frames must not leave a file that reads as a kept movie")
    }

    /// A writer that failed before its first frame ignores `cancelWriting()`
    /// (AVAssetWriter.h). Its header-only file used to stay: the engine kept
    /// the take as undelivered, pointed the user at it, and the next launch
    /// could not play it. The seam skips the call as such a writer does.
    func testATakeWithoutFramesLeavesNoFileEvenWhenCancellingDoesNothing() async throws {
        let (writer, url) = try makeWriter(audio: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the writer creates its file when it starts")
        queue.sync { writer.cancelWritingIgnoredForTesting = true }
        writer.requestStop(atSourceTime: CMTime(value: 10, timescale: 1))
        do {
            try await writer.finish()
            XCTFail("A take without frames must not succeed")
        } catch {
            XCTAssertEqual(error as? MP4WriterSession.WriterError, .noFrames)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "the empty take's file was left behind")
    }

    func testConcurrentFinishCompletesOnceAndRetainsTheResult() async throws {
        let (writer, url) = try makeWriter()
        try await append(writer, time: 100, buffer: RecordingMediaFixture.pixels())
        writer.requestStop(atSourceTime: CMTime(value: 101, timescale: 1))
        async let first = writer.finish()
        async let second = writer.finish()
        _ = try await (first, second)
        try await writer.finish()
        XCTAssertEqual(try decodedTimes(url).count, 2)
    }

    func testBothAudioTracksSurviveRealEncodingAndDecoding() async throws {
        let (writer, url) = try makeWriter(audio: true)
        let base = CMTime(value: 100, timescale: 1)
        let beforeStart = try RecordingMediaFixture.audio(samples: 960, pts: CMTimeSubtract(base, CMTime(value: 480, timescale: 48_000)))
        queue.sync { writer.handleMicSample(beforeStart); writer.handleSystemAudioSample(beforeStart) }
        try await append(writer, time: 100, buffer: RecordingMediaFixture.pixels())
        for index in 1..<50 {
            let sample = try RecordingMediaFixture.audio(samples: 960,
                pts: CMTimeAdd(base, CMTime(value: Int64(index * 960 - 480), timescale: 48_000)))
            queue.sync { writer.handleMicSample(sample); writer.handleSystemAudioSample(sample) }
        }
        writer.requestStop(atSourceTime: CMTime(value: 101, timescale: 1))
        try await writer.finish()
        let asset = AVAsset(url: url)
        let tracks = asset.tracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2)
        for track in tracks {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track,
                outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            reader.add(output)
            XCTAssertTrue(reader.startReading())
            var frames = 0
            while let sample = output.copyNextSampleBuffer() { frames += sample.numSamples }
            XCTAssertEqual(reader.status, .completed)
            XCTAssertGreaterThan(frames, 46_000)
            XCTAssertLessThan(frames, 51_000)
        }
    }

    func testCompletedFragmentsCanBeDecodedBeforeTheRecordingIsFinalized() async throws {
        let (writer, url) = try makeWriter()
        let buffer = try RecordingMediaFixture.pixels()
        // Accelerated media time, using the production writer. The copy is
        // taken while writing is still active, before any stop/finish call.
        for frame in 0..<600 {
            try await append(writer, time: 100 + Double(frame) / 30, buffer: buffer)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var recovered: URL?
        repeat {
            let snapshot = directory.appendingPathComponent(UUID().uuidString + ".mp4")
            try FileManager.default.copyItem(at: url, to: snapshot)
            let asset = AVAsset(url: snapshot)
            if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds >= 8 {
                recovered = snapshot
                break
            }
            try FileManager.default.removeItem(at: snapshot)
            try await Task.sleep(nanoseconds: 20_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        // Always stop the original even if the recovery expectation fails.
        writer.requestStop(atSourceTime: CMTime(value: 120, timescale: 1))
        try await writer.finish()
        let snapshot = try XCTUnwrap(recovered, "No playable fragment was flushed before finishWriting")
        XCTAssertGreaterThanOrEqual(try decodedTimes(snapshot).count, 240)
    }

    func testAnAudioFormatChangeIsReportedOnceAndDoesNotSilentlySucceed() async throws {
        let url = directory.appendingPathComponent("format-change.mp4")
        var failures = 0 // read and written only on the writer queue
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: false, recordMicAudio: true, onFailure: { _ in failures += 1 })
        let first = try RecordingMediaFixture.audio(rate: 48_000, pts: CMTime(value: 100, timescale: 1))
        let changed = try RecordingMediaFixture.audio(rate: 44_100, pts: CMTime(value: 101, timescale: 1))
        queue.sync {
            writer.handleMicSample(first)
            writer.handleMicSample(changed)
            writer.handleMicSample(changed)
            XCTAssertEqual(failures, 1)
        }
        writer.requestStop(atSourceTime: CMTime(value: 102, timescale: 1))
        do { try await writer.finish(); XCTFail("Changed audio format must be reported") }
        catch { XCTAssertTrue(error is MP4WriterSession.WriterError) }
    }

    func testSystemAudioPreRollAndSteadyAudioDoNotReportOverload() async throws {
        var failure: Error? // read and written only on the writer queue
        let url = directory.appendingPathComponent("system-audio.mp4")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 60, codec: codec,
            recordSystemAudio: true, recordMicAudio: false, onFailure: { failure = $0 })
        // Three seconds of audio before ScreenCaptureKit's first frame.
        var frame = 0
        func feed(until seconds: Double) throws {
            while Double(frame) / 48_000 < seconds {
                let sample = try RecordingMediaFixture.planarAudio(frames: 1024, pts: CMTime(value: Int64(4_800_000 + frame), timescale: 48_000))
                queue.sync { writer.handleSystemAudioSample(sample) }
                frame += 1024
            }
        }
        try feed(until: 3)
        let pixels = try RecordingMediaFixture.pixels()
        for index in 0..<180 { // three seconds of 60 fps video with audio in step
            try await append(writer, time: 103 + Double(index) / 60, buffer: pixels)
            try feed(until: 3 + Double(index + 1) / 60)
        }
        queue.sync { XCTAssertNil(failure, "system audio must not be reported as overload") }
        writer.requestStop(atSourceTime: CMTime(value: 106, timescale: 1))
        try await writer.finish()
        let track = try XCTUnwrap(AVAsset(url: url).tracks(withMediaType: .audio).first)
        XCTAssertEqual(track.timeRange.duration.seconds, 3, accuracy: 0.03)
    }

    /// A capture clock slightly faster than the sample count makes every
    /// buffer overlap its predecessor after about a second. Audio must keep
    /// going for the whole take instead of stopping at that point.
    func testDriftingSystemAudioClockKeepsAudioForTheWholeTake() async throws {
        let url = directory.appendingPathComponent("drift.mp4")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: true, recordMicAudio: false)
        let pixels = try RecordingMediaFixture.pixels()
        try await append(writer, time: 100, buffer: pixels)
        // PTS spacing is 0.3 samples short of the 1024-sample buffer length.
        let spacing = (1024.0 - 0.3) / 48_000
        var videoIndex = 1
        for index in 0..<470 { // about 10 s
            let pts = CMTime(seconds: 100 + Double(index) * spacing, preferredTimescale: 1_000_000_000)
            let sample = try RecordingMediaFixture.planarAudio(frames: 1024, pts: pts)
            queue.sync { writer.handleSystemAudioSample(sample) }
            while Double(videoIndex) / 30 < Double(index + 1) * spacing {
                try await append(writer, time: 100 + Double(videoIndex) / 30, buffer: pixels)
                videoIndex += 1
            }
        }
        writer.requestStop(atSourceTime: CMTime(value: 110, timescale: 1))
        try await writer.finish()
        let track = try XCTUnwrap(AVAsset(url: url).tracks(withMediaType: .audio).first)
        XCTAssertEqual(track.timeRange.duration.seconds, 10, accuracy: 0.1, "audio stopped part way through")
    }

    /// Audio that ends early (as when capture stopped delivering it) must not
    /// break exports whose trim starts after it: an all-empty audio track makes
    /// AVFoundation fail the whole export.
    func testTrimStartingAfterTheAudioEndsStillExports() async throws {
        let url = directory.appendingPathComponent("short-audio.mp4")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: true, recordMicAudio: false)
        let pixels = try RecordingMediaFixture.pixels()
        for index in 0..<120 { // 4 s of video, audio only for the first second
            try await append(writer, time: 100 + Double(index) / 30, buffer: pixels)
            if index < 30 {
                let sample = try RecordingMediaFixture.planarAudio(frames: 1600,
                    pts: CMTime(value: Int64(4_800_000 + index * 1600), timescale: 48_000))
                queue.sync { writer.handleSystemAudioSample(sample) }
            }
        }
        writer.requestStop(atSourceTime: CMTime(value: 104, timescale: 1))
        try await writer.finish()
        let asset = AVAsset(url: url)

        let overlapping = try VideoCompositionBuilder.build(asset: asset,
            pieces: [.init(kind: .normal, srcStart: 0.5, srcEnd: 3.5, compositionDuration: 3)], includeAudio: true)
        XCTAssertEqual(overlapping.audioTracks.count, 1)

        let silent = try VideoCompositionBuilder.build(asset: asset,
            pieces: [.init(kind: .normal, srcStart: 2, srcEnd: 3.5, compositionDuration: 1.5)], includeAudio: true)
        XCTAssertTrue(silent.audioTracks.isEmpty)
        XCTAssertTrue(silent.composition.tracks(withMediaType: .audio).isEmpty)
        let out = directory.appendingPathComponent("trimmed.mp4")
        try await VideoTranscoder.export(.init(asset: silent.composition, videoTrack: silent.videoTrack,
            audioTracks: silent.audioTracks, composition: nil,
            timeRange: CMTimeRange(start: .zero, duration: silent.composition.duration), outputURL: out,
            videoSettings: ExportFixture.plan(.high).outputSettings, decodedSize: nil, outputTransform: .identity))
        XCTAssertEqual(AVAsset(url: out).duration.seconds, 1.5, accuracy: 0.05)
    }

    func testAudioQueuedBeforeALateFirstFrameIsKept() async throws {
        let url = directory.appendingPathComponent("late-frame.mp4")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: true, recordMicAudio: false)
        // Audio for 100-103 s is delivered before the first frame, which was
        // captured at 100 s but delivered late.
        var frame = 0
        while frame < 3 * 48_000 {
            let sample = try RecordingMediaFixture.planarAudio(frames: 1024,
                pts: CMTime(value: Int64(4_800_000 + frame), timescale: 48_000))
            queue.sync { writer.handleSystemAudioSample(sample) }
            frame += 1024
        }
        let pixels = try RecordingMediaFixture.pixels()
        for index in 0..<90 { try await append(writer, time: 100 + Double(index) / 30, buffer: pixels) }
        writer.requestStop(atSourceTime: CMTime(value: 103, timescale: 1))
        try await writer.finish()
        let track = try XCTUnwrap(AVAsset(url: url).tracks(withMediaType: .audio).first)
        XCTAssertEqual(track.timeRange.duration.seconds, 3, accuracy: 0.05, "audio before a late frame was discarded")
    }

    func testStaticScreenHeartbeatsKeepAudioAndRecoveryFragmentsAdvancing() async throws {
        let (writer, url) = try makeWriter(audio: true)
        try await append(writer, time: 100, buffer: RecordingMediaFixture.pixels())
        // Twenty seconds of audio, but no new screen image after the first.
        for tick in 0..<1000 {
            let time = CMTime(value: Int64(4_800_000 + tick * 960), timescale: 48_000)
            if tick > 0, tick % 50 == 0 {
                let deadline = ProcessInfo.processInfo.systemUptime + 5
                while !queue.sync(execute: { writer.handleHeartbeat(atSourceTime: time) }) {
                    guard ProcessInfo.processInfo.systemUptime < deadline else {
                        XCTFail("Static heartbeat stalled"); throw CocoaError(.fileWriteUnknown)
                    }
                    try await Task.sleep(nanoseconds: 1_000_000)
                }
            }
            let sample = try RecordingMediaFixture.audio(samples: 960, pts: time, phaseSample: tick * 960)
            queue.sync { writer.handleMicSample(sample); writer.handleSystemAudioSample(sample) }
        }
        // Wait for async encoders to flush a completed fragment, still without
        // calling finish. A static take must not depend on another screen edit.
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var recovered: URL?
        repeat {
            let snapshot = directory.appendingPathComponent(UUID().uuidString + ".mp4")
            try FileManager.default.copyItem(at: url, to: snapshot)
            let asset = AVAsset(url: snapshot)
            if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds >= 8 {
                recovered = snapshot
                break
            }
            try FileManager.default.removeItem(at: snapshot)
            try await Task.sleep(nanoseconds: 20_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        writer.requestStop(atSourceTime: CMTime(value: 120, timescale: 1))
        try await writer.finish()
        let snapshot = try XCTUnwrap(recovered, "Static recording did not flush a recoverable fragment")
        XCTAssertGreaterThanOrEqual(try decodedTimes(snapshot).count, 8)
        let asset = AVAsset(url: url)
        XCTAssertEqual(asset.duration.seconds, 20, accuracy: 0.04)
        XCTAssertEqual(asset.tracks(withMediaType: .audio).count, 2)
        for track in asset.tracks(withMediaType: .audio) {
            XCTAssertEqual(track.timeRange.duration.seconds, 20, accuracy: 0.04)
        }
    }

    func testANewScreenImageArrivingJustBehindAHeartbeatIsNotLost() async throws {
        let (writer, url) = try makeWriter()
        let original = try RecordingMediaFixture.pixels(red: 20, green: 200)
        let changed = try RecordingMediaFixture.pixels(red: 230, green: 20)
        try await append(writer, time: 100, buffer: original)
        let heartbeatTime = CMTime(value: 101_050, timescale: 1000)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !queue.sync(execute: { writer.handleHeartbeat(atSourceTime: heartbeatTime) }) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CocoaError(.fileWriteUnknown) }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        // A screen frame was captured before the heartbeat but delivered after
        // it. This may be the only changed image before the screen goes idle.
        try await append(writer, time: 101.030, buffer: changed)
        // An actually older capture must still be rejected.
        XCTAssertFalse(queue.sync { writer.handleFrame(pixelBuffer: original,
            presentationTime: CMTime(value: 100_500, timescale: 1000)) })
        writer.requestStop(atSourceTime: CMTime(value: 102, timescale: 1))
        try await writer.finish()
        let asset = AVAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(asset.tracks(withMediaType: .video).first),
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var lastTime = -1.0, lastRed: UInt8 = 0, lastGreen: UInt8 = 0
        while let frame = output.copyNextSampleBuffer() {
            XCTAssertGreaterThan(frame.presentationTimeStamp.seconds, lastTime)
            lastTime = frame.presentationTimeStamp.seconds
            let buffer = try XCTUnwrap(frame.imageBuffer)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            lastRed = base[2]; lastGreen = base[1]
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertGreaterThan(lastRed, 200)
        XCTAssertLessThan(lastGreen, 40)
        XCTAssertEqual(asset.duration.seconds, 2, accuracy: 0.001)
    }
    func testSilentSystemAudioDoesNotStarveMicrophoneOrFinalTail() async throws {
        let (writer, url) = try makeWriter(audio: true)
        let pixels = try RecordingMediaFixture.pixels()
        for tick in 0..<3000 { // 60 seconds of mic, no system buffers at all.
            let pts = CMTime(value: Int64(4_800_000 + tick * 960), timescale: 48_000)
            if tick % 5 == 0 { try await append(writer, time: pts.seconds, buffer: pixels) }
            let mic = try RecordingMediaFixture.audio(samples: 960, pts: pts, phaseSample: tick * 960)
            queue.sync { writer.handleMicSample(mic) }
        }
        writer.requestStop(atSourceTime: CMTime(value: 160, timescale: 1))
        try await writer.finish()
        let asset = AVAsset(url: url)
        let tracks = asset.tracks(withMediaType: .audio)
        XCTAssertFalse(tracks.isEmpty)
        let mic = try XCTUnwrap(tracks.first)
        XCTAssertEqual(mic.timeRange.duration.seconds, 60, accuracy: 0.03)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: mic, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var frames = 0
        while let sample = output.copyNextSampleBuffer() { frames += sample.numSamples }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertGreaterThanOrEqual(frames, 60 * 48_000 - 1024, "The final queued mic buffers must be drained")
    }

    func testSystemAudioCanStartAfterAQuietIntervalWithOrWithoutMicrophone() async throws {
        for micEnabled in [false, true] {
            let url = directory.appendingPathComponent("late-system-\(micEnabled).mp4")
            let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
                recordSystemAudio: true, recordMicAudio: micEnabled)
            let pixels = try RecordingMediaFixture.pixels()
            for tick in 0..<400 {
                let pts = CMTime(value: Int64(4_800_000 + tick * 960), timescale: 48_000)
                if tick % 5 == 0 { try await append(writer, time: pts.seconds, buffer: pixels) }
                if micEnabled {
                    let mic = try RecordingMediaFixture.audio(samples: 960, pts: pts, phaseSample: tick * 960)
                    queue.sync { writer.handleMicSample(mic) }
                }
                if tick >= 250 {
                    let system = try RecordingMediaFixture.planarAudio(frames: 960, pts: pts, firstValue: 100_000)
                    queue.sync { writer.handleSystemAudioSample(system) }
                }
            }
            writer.requestStop(atSourceTime: CMTime(value: 108, timescale: 1))
            try await writer.finish()
            let asset = AVAsset(url: url)
            let system = try XCTUnwrap(asset.tracks(withMediaType: .audio).last)
            XCTAssertEqual(system.timeRange.end.seconds, 8, accuracy: 0.03)
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: CMTime(value: 51, timescale: 10), duration: CMTime(value: 1, timescale: 10))
            let output = AVAssetReaderTrackOutput(track: system, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
            reader.add(output)
            XCTAssertTrue(reader.startReading())
            var peak: Float = 0
            while let sample = output.copyNextSampleBuffer(), let block = sample.dataBuffer {
                let size = CMBlockBufferGetDataLength(block)
                var values = [Float](repeating: 0, count: size / MemoryLayout<Float>.size)
                let status = values.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
                }
                XCTAssertEqual(status, noErr)
                peak = max(peak, values.map { abs($0) }.max() ?? 0)
            }
            XCTAssertEqual(reader.status, .completed)
            XCTAssertGreaterThan(peak, 0.05, "Real system audio must survive its return after silence")
        }
    }

    // MARK: Microphone continuity (#18)

    /// Mono Float32 PCM of the movie's first audio track (the microphone).
    private func decodedMicrophone(_ url: URL) throws -> [Float] {
        let asset = AVAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(asset.tracks(withMediaType: .audio).first),
            outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
                             AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var pcm: [Float] = []
        while let sample = output.copyNextSampleBuffer(), let block = sample.dataBuffer {
            let size = CMBlockBufferGetDataLength(block)
            var values = [Float](repeating: 0, count: size / MemoryLayout<Float>.size)
            let status = values.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
            }
            XCTAssertEqual(status, noErr)
            pcm += values
        }
        XCTAssertEqual(reader.status, .completed, "\(String(describing: reader.error))")
        return pcm
    }

    /// Feeds `buffers` microphone buffers of a continuous 440 Hz tone, 960
    /// samples each, the `index`th stamped `offset(index)` samples away from
    /// its nominal time, and returns the decoded microphone track.
    private func recordMicrophone(buffers: Int, offset: (Int) -> Double) async throws -> [Float] {
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: false, recordMicAudio: true)
        let pixels = try RecordingMediaFixture.pixels()
        let length = 960
        for index in 0..<buffers {
            if index % 5 == 0 { try await append(writer, time: 100 + Double(index * length) / 48_000, buffer: pixels) }
            let pts = CMTime(seconds: 100 + (Double(index * length) + offset(index)) / 48_000,
                             preferredTimescale: 1_000_000_000)
            let sample = try RecordingMediaFixture.audio(samples: length, pts: pts, frequency: 440,
                                                         phaseSample: index * length, amplitude: 0.5)
            queue.sync { writer.handleMicSample(sample) }
        }
        writer.requestStop(atSourceTime: CMTime(seconds: 101 + Double(buffers * length) / 48_000,
                                                preferredTimescale: 48_000))
        try await writer.finish()
        return try decodedMicrophone(url)
    }

    /// Converting each microphone buffer to host time jitters its timestamp
    /// by a fraction of a sample. Trimming every such overlap up to a whole
    /// frame cut a sample out of about every other buffer: a buzz (#18).
    func testJitteredMicrophoneTimestampsKeepEverySampleAndAContinuousWave() async throws {
        let buffers = 500
        // AAC's round trip itself returns one sample less: compare with
        // perfectly contiguous timestamps rather than with the input count.
        let contiguous = try await recordMicrophone(buffers: buffers) { _ in 0 }
        let pcm = try await recordMicrophone(buffers: buffers) { $0 == 0 ? 0 : 0.45 * sin(Double($0) * 2.3) }
        XCTAssertGreaterThanOrEqual(contiguous.count, buffers * 960 - 1)
        XCTAssertEqual(pcm.count, contiguous.count, "no sample may be lost to timestamp jitter")
        // Each 100 ms window holds exactly 44 periods. Its phase against an
        // ideal continuous tone stays put unless samples went missing: one
        // lost sample moves it by 0.058 rad.
        let omega = 2 * Double.pi * 440 / 48_000
        var phases: [Double] = []
        var start = 4_800
        while start + 4_800 <= pcm.count - 4_800 {
            var sine = 0.0, cosine = 0.0
            for n in start..<(start + 4_800) {
                sine += Double(pcm[n]) * sin(omega * Double(n))
                cosine += Double(pcm[n]) * cos(omega * Double(n))
            }
            phases.append(atan2(cosine, sine))
            start += 4_800
        }
        XCTAssertGreaterThan(phases.count, 90)
        let reference = try XCTUnwrap(phases.first)
        let worst = phases.map { abs(atan2(sin($0 - reference), cos($0 - reference))) }.max() ?? 0
        XCTAssertLessThan(worst, 0.02, "the tone stepped at a buffer join")
    }

    /// A microphone clock 0.3 samples per buffer fast loses one sample per
    /// whole sample of drift, not one per buffer.
    func testADriftingMicrophoneClockLosesOnlyTheDrift() async throws {
        let buffers = 500
        let contiguous = try await recordMicrophone(buffers: buffers) { _ in 0 }
        let pcm = try await recordMicrophone(buffers: buffers) { -0.3 * Double($0) }
        let drift = 0.3 * Double(buffers - 1)
        XCTAssertEqual(Double(contiguous.count - pcm.count), drift, accuracy: 1)
    }

    // MARK: Finalization keeps the take

    /// When an input gets ready just as macshot starts to wait for it,
    /// AVFoundation may never ask for the last frame and the sound that is
    /// left. The take was given up as unfinished after 15 s.
    func testATakeIsFinishedAlsoWhenTheWriterNeverAsksForItsEnd() async throws {
        let url = directory.appendingPathComponent("never-asked.mp4")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: true, recordMicAudio: true)
        let pixels = try RecordingMediaFixture.pixels()
        for frame in 0..<60 {
            try await append(writer, time: 100 + Double(frame) / 30, buffer: pixels)
            let sound = try RecordingMediaFixture.audio(samples: 1600,
                pts: CMTime(value: Int64(4_800_000 + frame * 1600), timescale: 48_000), phaseSample: frame * 1600)
            queue.sync { writer.handleMicSample(sound); writer.handleSystemAudioSample(sound) }
        }
        AVAssetWriterInput.neverAsksForTesting = true
        defer { AVAssetWriterInput.neverAsksForTesting = false }
        writer.requestStop(atSourceTime: CMTime(value: 103, timescale: 1))
        let start = ProcessInfo.processInfo.systemUptime
        try await writer.finish()
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 5)
        let duration = try await AVURLAsset(url: url).load(.duration)
        XCTAssertEqual(duration.seconds, 3, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(try decodedTimes(url).last), 3 - 1.0 / 30, accuracy: 0.01, "the last frame lasts until the stop")
        XCTAssertGreaterThanOrEqual(try decodedMicrophone(url).count, 60 * 1600 - 1)
    }

    /// A writer warning still leaves a complete movie. It must come back with
    /// the warning, not be withheld.
    private func assertWarningFinishesThePlayableMovie(_ writer: MP4WriterSession, url: URL,
                                                       warning: MP4WriterSession.WriterError) async throws {
        writer.requestStop(atSourceTime: CMTime(value: 103, timescale: 1))
        let finished = try await writer.finish()
        XCTAssertEqual(finished.warning as? MP4WriterSession.WriterError, warning)
        let duration = try await AVURLAsset(url: url).load(.duration)
        XCTAssertGreaterThanOrEqual(duration.seconds, 2.9)
        XCTAssertFalse(try decodedTimes(url).isEmpty)
        XCTAssertFalse(try decodedMicrophone(url).isEmpty, "audio written before the warning is kept")
    }

    /// The encoder stops taking audio for longer than the queue can hold:
    /// the writer drops the oldest audio until it gives up on the take.
    func testAudioOverloadStillFinishesAPlayableMovieWithAWarning() async throws {
        let url = directory.appendingPathComponent("overload.mp4")
        var failure: Error? // read and written only on the writer queue
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: false, recordMicAudio: true, onFailure: { failure = $0 })
        let pixels = try RecordingMediaFixture.pixels()
        func mic(_ tick: Int) throws -> CMSampleBuffer {
            try RecordingMediaFixture.audio(samples: 960,
                pts: CMTime(value: Int64(4_800_000 + tick * 960), timescale: 48_000), phaseSample: tick * 960)
        }
        for tick in 0..<50 {
            if tick % 5 == 0 { try await append(writer, time: 100 + Double(tick) / 50, buffer: pixels) }
            let sample = try mic(tick)
            queue.sync { writer.handleMicSample(sample) }
        }
        queue.sync { writer.encoderStalledForTesting = true }
        // 10 s fill the queue, then 30 s of dropped audio end the take.
        var tick = 50
        while tick < 3_000, queue.sync(execute: { failure == nil }) {
            let sample = try mic(tick)
            queue.sync { writer.handleMicSample(sample) }
            tick += 1
        }
        let reported = try XCTUnwrap(queue.sync { failure }, "the stalled take never reported an overload")
        XCTAssertEqual(reported as? MP4WriterSession.WriterError, .audioOverload)
        XCTAssertGreaterThan(tick, 50 + 40 * 50 - 10, "overload reported before 30 s of audio were dropped")
        queue.sync { writer.encoderStalledForTesting = false }
        try await assertWarningFinishesThePlayableMovie(writer, url: url, warning: .audioOverload)
    }

    func testAFormatChangeStillFinishesAPlayableMovieWithAWarning() async throws {
        let url = directory.appendingPathComponent("format-warning.mp4")
        var failures = 0 // read and written only on the writer queue
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: false, recordMicAudio: true, onFailure: { _ in failures += 1 })
        let pixels = try RecordingMediaFixture.pixels()
        for frame in 0..<30 {
            try await append(writer, time: 100 + Double(frame) / 30, buffer: pixels)
            let mic = try RecordingMediaFixture.audio(samples: 1600,
                pts: CMTime(value: Int64(4_800_000 + frame * 1600), timescale: 48_000), phaseSample: frame * 1600)
            queue.sync { writer.handleMicSample(mic) }
        }
        let changed = try RecordingMediaFixture.audio(rate: 44_100, pts: CMTime(value: 101, timescale: 1))
        queue.sync {
            writer.handleMicSample(changed)
            XCTAssertEqual(failures, 1)
        }
        try await assertWarningFinishesThePlayableMovie(writer, url: url, warning: .audioFormatChanged)
    }

    /// A finalization that outlives its deadline reports the take as not
    /// finished but never deletes it, as `cancelWriting()` did. The writer
    /// stays alive so AVFoundation can still complete the movie.
    func testAFinalizationTimeoutLeavesTheMovieOnDisk() async throws {
        let url = directory.appendingPathComponent("stalled.mp4")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: false, recordMicAudio: true, finalizationTimeout: 0.1)
        let pixels = try RecordingMediaFixture.pixels()
        for frame in 0..<60 {
            try await append(writer, time: 100 + Double(frame) / 30, buffer: pixels)
            let mic = try RecordingMediaFixture.audio(samples: 1600,
                pts: CMTime(value: Int64(4_800_000 + frame * 1600), timescale: 48_000), phaseSample: frame * 1600)
            queue.sync { writer.handleMicSample(mic) }
        }
        let parkedBefore = MP4WriterSession.parkedWriterCount
        queue.sync { writer.encoderStalledForTesting = true }
        writer.requestStop(atSourceTime: CMTime(value: 102, timescale: 1))
        do {
            try await writer.finish()
            XCTFail("A finalization that never drained must not report a finished take")
        } catch {
            XCTAssertEqual(error as? MP4WriterSession.WriterError, .finalizationTimedOut)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the take was deleted")
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while MP4WriterSession.parkedWriterCount > parkedBefore, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(MP4WriterSession.parkedWriterCount, parkedBefore, "the parked writer was never released")
        let duration = try await AVURLAsset(url: url).load(.duration)
        XCTAssertGreaterThan(duration.seconds, 1.5)
        XCTAssertGreaterThanOrEqual(try decodedTimes(url).count, 50)
    }

    /// Waits until no writer is parked, or `timeout` passes. Returns whether
    /// none is left.
    private func waitForParkedWriters(timeout: TimeInterval) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while MP4WriterSession.parkedWriterCount > 0 {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    /// Finishes a two-second take while `finishWriting` is held back, as when
    /// finishing hangs: the watchdog reports the take unfinished after
    /// `finalizationTimeout` and parks the writer. AVFoundation is asked to
    /// finish the movie only when the returned call is released.
    private func parkedTake(named name: String,
                            finalizationTimeout: TimeInterval) async throws -> (url: URL, finishWriting: HeldCall) {
        let noneParked = await waitForParkedWriters(timeout: 10)
        XCTAssertTrue(noneParked, "an earlier test left a writer parked")
        let url = directory.appendingPathComponent(name)
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30, codec: codec,
            recordSystemAudio: false, recordMicAudio: false, finalizationTimeout: finalizationTimeout)
        let pixels = try RecordingMediaFixture.pixels()
        for frame in 0..<60 {
            try await append(writer, time: 100 + Double(frame) / 30, buffer: pixels)
        }
        let finishWriting = HeldCall()
        queue.sync { writer.finishWritingGateForTesting = { finishWriting.hold($0) } }
        writer.requestStop(atSourceTime: CMTime(value: 102, timescale: 1))
        do {
            try await writer.finish()
            XCTFail("A finish that outlived its deadline must not report a finished take")
        } catch {
            XCTAssertEqual(error as? MP4WriterSession.WriterError, .finalizationTimedOut)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the take was deleted")
        XCTAssertEqual(MP4WriterSession.parkedWriterCount, 1, "the finishing writer must stay alive")
        return (url, finishWriting)
    }

    /// The realistic hang: every input drained and `finishWriting` is running
    /// when the deadline passes. The take is reported unfinished, the writer
    /// stays parked until AVFoundation completes the movie, and Quit's wait
    /// ends as soon as it does.
    func testATimeoutWhileFinishWritingRunsKeepsTheWriterUntilItCompletes() async throws {
        let (url, finishWriting) = try await parkedTake(named: "finishing.mp4", finalizationTimeout: 2)
        defer { queue.async { finishWriting.release() } }
        XCTAssertTrue(MP4WriterSession.parkedWritersHoldUpQuit, "Quit must wait for a writer parked just now")
        let start = ProcessInfo.processInfo.systemUptime
        queue.async { finishWriting.release() }
        let completed = await MP4WriterSession.waitForParkedWritersBeforeQuit()
        XCTAssertTrue(completed, "the parked writer was never released")
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1.5,
                          "Quit kept waiting after the movie completed")
        // AVFoundation completed the movie after the take was reported.
        let duration = try await AVURLAsset(url: url).load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.1)
        XCTAssertGreaterThanOrEqual(try decodedTimes(url).count, 60)
    }

    /// The hang the watchdog exists for: AVFoundation never completes the
    /// movie. Quit waits for the parked writer once, for at most its
    /// finalization timeout, then the Quit it retries exits. When the writer
    /// still counted as active work on that retry, every retry drained again
    /// and Quit, logout, a Sparkle install and Restart macshot never finished.
    func testQuitWaitsOnceForAWriterThatNeverFinishes() async throws {
        let (url, finishWriting) = try await parkedTake(named: "never-finishes.mp4", finalizationTimeout: 1)
        defer { queue.async { finishWriting.release() } }
        let termination = ApplicationTerminationCoordinator()
        var drains = 0
        var retries: [NSApplication.TerminateReply] = []
        let exited = expectation(description: "the retried Quit exits")
        // What applicationShouldTerminate does about parked writers. `terminate`
        // stands in for NSApp.terminate(nil), which asks again; a regression
        // stops after a few rounds instead of draining through later tests.
        func quit() -> NSApplication.TerminateReply {
            termination.request(hasActiveWork: MP4WriterSession.parkedWritersHoldUpQuit, drain: {
                drains += 1
                let completed = await MP4WriterSession.waitForParkedWritersBeforeQuit()
                XCTAssertFalse(completed, "the movie must still be unfinished")
            }, terminate: {
                guard retries.count < 3 else { return }
                let reply = quit()
                retries.append(reply)
                if reply == .terminateNow { exited.fulfill() }
            })
        }
        let start = ProcessInfo.processInfo.systemUptime
        XCTAssertEqual(quit(), .terminateCancel, "Quit must give the parked writer its window")
        await fulfillment(of: [exited], timeout: 10)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 3, "Quit waited past the writer's window")
        XCTAssertEqual(drains, 1, "Quit waited for the writer more than once")
        XCTAssertEqual(retries, [.terminateNow])
        XCTAssertEqual(MP4WriterSession.parkedWriterCount, 1, "the movie was still finishing when Quit went ahead")
        XCTAssertEqual(quit(), .terminateNow, "a later Quit must not wait for the writer again")

        // AVFoundation completes the movie after all, and no writer stays parked.
        queue.async { finishWriting.release() }
        let released = await waitForParkedWriters(timeout: 15)
        XCTAssertTrue(released, "the parked writer was never released")
        XCTAssertGreaterThanOrEqual(try decodedTimes(url).count, 60)
    }
}

/// A call held back until `release()`, which makes it at most once. Used on
/// the writer queue only.
nonisolated private final class HeldCall: @unchecked Sendable {
    private var call: (() -> Void)?

    func hold(_ call: @escaping () -> Void) { self.call = call }

    func release() {
        let call = self.call
        self.call = nil
        call?()
    }
}

/// Nothing about a take may depend on its codec: durability, pauses, sound and
/// timing are held to the same tests.
final class HEVCRecordingWriterTests: RecordingWriterTests {
    override var codec: VideoCodec { .hevc }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try RecordingMediaFixture.skipWithoutHEVCEncoder()
    }
}

/// Stopping a take never waits for good on ScreenCaptureKit or the camera's
/// writer: the screen take's own watchdog starts only after those steps.
@MainActor
final class RecordingFinalizationStepTests: XCTestCase {
    private final class Gate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var open = false
        func wait() async {
            if open { return }
            await withCheckedContinuation { waiter = $0 }
        }
        func release() { open = true; waiter?.resume(); waiter = nil }
    }

    func testAStepThatNeverAnswersIsLeftBehind() async {
        let gate = Gate()
        let finished = await RecordingEngine.waitAtMost(0.05) { await gate.wait() }
        XCTAssertFalse(finished, "finalization moves on without it")
        gate.release()  // the abandoned step still ends when it can
    }

    func testAStepThatAnswersInTimeIsWaitedFor() async {
        let gate = Gate()
        gate.release()
        let finished = await RecordingEngine.waitAtMost(5) { await gate.wait() }
        XCTAssertTrue(finished)
    }
}

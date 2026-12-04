import AVFoundation
import XCTest

/// Joining a continuous capture stream onto the audio already written (#18).
final class AudioBoundaryPolicyTests: XCTestCase {
    private let frame = CMTime(value: 1, timescale: 48_000)

    /// A buffer that starts `overlapFrames` before a boundary at 100 s, timed
    /// in thousandths of a frame so the overlap is exact.
    private func decision(overlapFrames: Double, frames: Int = 960, continuous: Bool = true) -> AudioBoundaryPolicy.Decision {
        let boundary = CMTime(value: 4_800_000, timescale: 48_000)
        let pts = CMTime(value: 4_800_000_000 - Int64((overlapFrames * 1000).rounded()), timescale: 48_000_000)
        return AudioBoundaryPolicy.decision(presentationTime: pts, duration: CMTime(value: Int64(frames), timescale: 48_000),
                                            frameDuration: frame, boundary: boundary, continuous: continuous)
    }

    func testASubFrameOverlapMovesOntoTheBoundaryWithoutDroppingAFrame() throws {
        XCTAssertEqual(decision(overlapFrames: 0.3), .join(trimFrames: 0))
        XCTAssertEqual(decision(overlapFrames: 0.999), .join(trimFrames: 0))
        let boundary = CMTime(value: 4_800_000, timescale: 48_000)
        let pts = CMTime(seconds: 100 - 0.3 / 48_000, preferredTimescale: 1_000_000_000)
        let sample = try RecordingMediaFixture.audio(samples: 960, pts: pts, phaseSample: 7)
        let joined = try XCTUnwrap(RecordingSampleValidation.audio(sample, droppingLeadingFrames: 0, presentationTime: boundary))
        XCTAssertEqual(joined.numSamples, 960, "jitter must not cost a sample")
        XCTAssertEqual(joined.presentationTimeStamp, boundary)
        XCTAssertEqual(try pcm(joined), try pcm(sample))
    }

    func testOnlyWholeFramesOfOverlapAreTrimmed() throws {
        XCTAssertEqual(decision(overlapFrames: 1), .join(trimFrames: 1))
        XCTAssertEqual(decision(overlapFrames: 2.7), .join(trimFrames: 2))
        XCTAssertEqual(decision(overlapFrames: 900.5), .join(trimFrames: 900), "18.76 ms is still jitter")
        let boundary = CMTime(value: 4_800_000, timescale: 48_000)
        let pts = CMTime(seconds: 100 - 2.7 / 48_000, preferredTimescale: 1_000_000_000)
        let sample = try RecordingMediaFixture.audio(samples: 960, pts: pts, phaseSample: 7)
        let joined = try XCTUnwrap(RecordingSampleValidation.audio(sample, droppingLeadingFrames: 2, presentationTime: boundary))
        XCTAssertEqual(joined.numSamples, 958)
        XCTAssertEqual(joined.presentationTimeStamp, boundary)
        XCTAssertEqual(joined.duration, CMTime(value: 958, timescale: 48_000))
        XCTAssertEqual(try pcm(joined), Array(try pcm(sample).dropFirst(2)))
    }

    func testDiscontinuitiesKeepTheStartBoundaryTrim() {
        XCTAssertEqual(decision(overlapFrames: 960 + 1, frames: 2048), .trimToBoundary, "20 ms or more is not jitter")
        XCTAssertEqual(decision(overlapFrames: 0.3, continuous: false), .trimToBoundary, "session start or resume")
        XCTAssertEqual(decision(overlapFrames: 0), .append)
        XCTAssertEqual(decision(overlapFrames: -0.4), .append, "a buffer starting after the boundary is untouched")
        XCTAssertEqual(decision(overlapFrames: 960), .drop, "a buffer ending at the boundary adds nothing")
        XCTAssertEqual(AudioBoundaryPolicy.decision(presentationTime: CMTime(value: 4_799_999, timescale: 48_000),
            duration: CMTime(value: 960, timescale: 48_000), frameDuration: .invalid,
            boundary: CMTime(value: 4_800_000, timescale: 48_000), continuous: true), .trimToBoundary,
            "without a known frame duration only the start-boundary trim is safe")
    }

    /// A clock 0.3 samples per buffer fast: the stream loses one frame each
    /// time the overlap adds up to one, exactly the drift, never one per buffer.
    func testCumulativeTrimmingEqualsCumulativeDrift() {
        let length = 1024, buffers = 470
        let spacing = (Double(length) - 0.3) / 48_000
        var boundary = CMTime.invalid
        var trimmed = 0, buffersThatLostFrames = 0
        for index in 0..<buffers {
            let pts = CMTime(seconds: 100 + Double(index) * spacing, preferredTimescale: 1_000_000_000)
            let duration = CMTime(value: Int64(length), timescale: 48_000)
            guard boundary.isNumeric else { boundary = CMTimeAdd(pts, duration); continue }
            switch AudioBoundaryPolicy.decision(presentationTime: pts, duration: duration, frameDuration: frame,
                                                boundary: boundary, continuous: true) {
            case .join(let frames):
                trimmed += frames
                if frames > 0 { buffersThatLostFrames += 1 }
                boundary = CMTimeAdd(boundary, CMTime(value: Int64(length - frames), timescale: 48_000))
            case .append:
                boundary = CMTimeAdd(pts, duration)
            case let other:
                XCTFail("unexpected \(other) at buffer \(index)")
            }
        }
        let drift = 0.3 * Double(buffers - 1)
        XCTAssertEqual(Double(trimmed), drift, accuracy: 1)
        XCTAssertEqual(buffersThatLostFrames, trimmed, "drift is corrected one frame at a time")
    }

    /// Sub-sample timestamp jitter with no drift costs nothing at all.
    func testJitterWithoutDriftNeverTrims() {
        let length = 960
        var boundary = CMTime.invalid
        for index in 0..<2_000 {
            let jitter = 0.45 * sin(Double(index) * 2.3)
            let pts = CMTime(seconds: 100 + (Double(index * length) + jitter) / 48_000, preferredTimescale: 1_000_000_000)
            let duration = CMTime(value: Int64(length), timescale: 48_000)
            guard boundary.isNumeric else { boundary = CMTimeAdd(pts, duration); continue }
            switch AudioBoundaryPolicy.decision(presentationTime: pts, duration: duration, frameDuration: frame,
                                                boundary: boundary, continuous: true) {
            case .join(let frames):
                XCTAssertEqual(frames, 0, "buffer \(index)")
                boundary = CMTimeAdd(boundary, duration)
            case .append:
                boundary = CMTimeAdd(pts, duration)
            case let other:
                XCTFail("unexpected \(other) at buffer \(index)")
            }
        }
    }

    func testJoiningNonInterleavedAudioKeepsEveryChannel() throws {
        let boundary = CMTime(value: 48_000, timescale: 48_000)
        let sample = try RecordingMediaFixture.planarAudio(frames: 1024,
            pts: CMTime(seconds: 1 - 3.4 / 48_000, preferredTimescale: 1_000_000_000), firstValue: 11)
        for drop in [0, 3] {
            let joined = try XCTUnwrap(RecordingSampleValidation.audio(sample, droppingLeadingFrames: drop,
                                                                      presentationTime: boundary))
            XCTAssertEqual(joined.numSamples, 1024 - drop)
            XCTAssertEqual(joined.presentationTimeStamp, boundary)
            let channels = try RecordingMediaFixture.planarChannels(joined)
            XCTAssertEqual(channels.count, 2)
            XCTAssertEqual(channels[0].count, 1024 - drop)
            XCTAssertEqual(channels[0].first, Float(11 + drop) / 1_000_000)
            XCTAssertEqual(channels[1].first, -Float(11 + drop) / 1_000_000)
            XCTAssertEqual(channels[0].last, Float(11 + 1023) / 1_000_000)
        }
        XCTAssertNil(RecordingSampleValidation.audio(sample, droppingLeadingFrames: 1024, presentationTime: boundary))
        XCTAssertNil(RecordingSampleValidation.audio(sample, droppingLeadingFrames: -1, presentationTime: boundary))
    }

    private func pcm(_ sample: CMSampleBuffer) throws -> [Float] {
        let block = try XCTUnwrap(sample.dataBuffer)
        let size = CMBlockBufferGetDataLength(block)
        var values = [Float](repeating: 0, count: size / MemoryLayout<Float>.size)
        let status = values.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
        }
        XCTAssertEqual(status, noErr)
        return values
    }
}

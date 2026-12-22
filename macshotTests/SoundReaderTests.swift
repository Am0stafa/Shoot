import AVFoundation
import XCTest

/// Sounds at any sample rate come out of the mixer where the timeline has them.
@MainActor
final class SoundReaderTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private static let rates = [8_000, 16_000, 22_050, 44_100, 48_000, 96_000]

    /// Rises from 300 Hz to 2.5 kHz in a second, so that being off by a tenth
    /// of a sample shows.
    nonisolated private static let chirp: StudioAudioFixture.Sound = { time in
        guard time > 0, time < 1 else { return 0 }
        return Float(0.4 * min(1, time / 0.02, (1 - time) / 0.02) * sin(2 * .pi * (300 * time + 1_100 * time * time)))
    }

    func testResamplingMovesNothingWhateverTheBlocksAre() throws {
        for rate in Self.rates where rate != 48_000 {
            let resampler = try XCTUnwrap(SoundResampler(from: rate, to: 48_000, channels: 2))
            // The right side is the left one upside down, at half the volume.
            let sound = (0..<rate).flatMap { frame -> [Float] in
                let value = Self.chirp(Double(frame) / Double(rate))
                return [value, -value / 2]
            }
            // Twice: a sound after `finish` has nothing to do with the last one.
            for round in 1...2 {
                var result: [Float] = [], position = 0, size = 1
                while position < rate {
                    let count = min(size, rate - position)
                    result += resampler.add(Array(sound[(2 * position)..<(2 * (position + count))]))
                    position += count
                    size = size * 3 % 10_007 + 1
                }
                result += resampler.finish()
                XCTAssertEqual(result.count / 2, 48_000, accuracy: 2, "\(rate) Hz, round \(round)")
                let worst = (0..<result.count / 2).map { frame -> Float in
                    let value = Self.chirp(Double(frame) / 48_000)
                    return max(abs(result[2 * frame] - value), abs(result[2 * frame + 1] + value / 2))
                }.max()
                XCTAssertLessThan(try XCTUnwrap(worst), 0.002, "\(rate) Hz, round \(round)")
            }
        }
    }

    /// A reader that resamples loses count of silence: at 44.1 kHz the first
    /// of these would be 12.7 ms early, the second 19 ms.
    func testSilenceDoesNotMoveASound() throws {
        let places = [10.0, 16.0]
        for rate in Self.rates {
            for ext in ["caf", "m4a"] where ext == "caf" || rate >= 44_100 && rate <= 48_000 {
                let url = directory.appendingPathComponent("\(rate).\(ext)")
                try StudioAudioFixture.write(Self.chirp, seconds: 1, rate: Double(rate), to: url)
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let source = try XCTUnwrap(asset.tracks(withMediaType: .audio).first)
                XCTAssertEqual(SoundReader.rate(of: source), rate)
                let composition = AVMutableComposition()
                let track = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
                track.naturalTimeScale = CMTimeScale(rate)
                for place in places {
                    try track.insertTimeRange(source.timeRange, of: source, at: CMTime(seconds: place, preferredTimescale: CMTimeScale(rate)))
                }
                // From somewhere in the silence.
                let start = CMTime(value: 1, timescale: 2)
                let reader = try AVAssetReader(asset: composition)
                reader.timeRange = CMTimeRange(start: start, end: composition.duration)
                let mix = try AudioMixdown(tracks: [track], mix: nil, channels: 1, timeRange: reader.timeRange, reader: reader)
                XCTAssertTrue(reader.startReading())
                var samples: [Float] = []
                while let buffer = mix.copyNextSampleBuffer() {
                    let data = try XCTUnwrap(buffer.dataBuffer)
                    var block = [Float](repeating: 0, count: CMBlockBufferGetDataLength(data) / 4)
                    block.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
                    samples += block
                }
                XCTAssertEqual(reader.status, .completed)
                XCTAssertEqual(Double(samples.count) / 48_000, 17 - start.seconds, accuracy: 0.001, "\(rate) Hz, \(ext)")
                let worst = samples.indices.map { index -> Float in
                    let time = start.seconds + Double(index) / 48_000
                    return abs(samples[index] - Self.chirp(time - places[0]) - Self.chirp(time - places[1]))
                }.max()
                // AAC changes a sound a little, a sample's shift ten times more.
                XCTAssertLessThan(try XCTUnwrap(worst), ext == "caf" ? 0.01 : 0.03, "\(rate) Hz, \(ext)")
            }
        }
    }
}

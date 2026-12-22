import AVFoundation
import XCTest

final class SoundEffectTests: XCTestCase {
    private typealias Entry = EffectsCompositionInstruction.TimeMapEntry

    private func click(_ time: Double, up: Double? = nil) -> CursorRecording.Click {
        .init(time: time, upTime: up, button: .left, position: .zero)
    }

    private func times(_ events: [SoundEffectEvent]) -> [Double] { events.map { Double($0.frame) / Double(SoundEffect.sampleRate) } }

    func testEverySoundStartsAtOnceAndEndsInSilence() {
        for effect in SoundEffect.allCases {
            for version in 0..<SoundEffect.versions {
                let samples = effect.samples(version: version).map { Float($0) / 32_768 }
                let loudest = samples.map(abs).max() ?? 0
                XCTAssertGreaterThan(loudest, 0.05)
                XCTAssertLessThan(loudest, 0.25, "soft: speech is louder")
                XCTAssertLessThan(try XCTUnwrap(samples.firstIndex { abs($0) > loudest / 2 }), 48, "within 2 ms of the click")
                XCTAssertEqual(try XCTUnwrap(samples.first), 0, accuracy: 0.001)
                XCTAssertEqual(try XCTUnwrap(samples.last), 0, accuracy: 0.001)
                XCTAssertLessThan(abs(samples.reduce(0, +)) / Float(samples.count), 0.005)
            }
            XCTAssertEqual(Set((0..<SoundEffect.versions).map { effect.samples(version: $0) }).count, SoundEffect.versions)
        }
    }

    func testClicksAndKeysLandInOrder() {
        let events = SoundEffectEvent.events(clicks: [click(1, up: 1.2), click(3)], keys: [0.5, 2],
                                             through: [Entry(compStart: 0, compEnd: 4, sourceStart: 0, factor: 1)])
        XCTAssertEqual(events.map(\.effect), [.key, .press, .release, .key, .press])
        XCTAssertEqual(times(events), [0.5, 1, 1.2, 2, 3])
    }

    func testAButtonHeldThroughACutOnlyComesUp() {
        let events = SoundEffectEvent.events(clicks: [click(1.5, up: 2.5)], keys: [],
                                             through: [Entry(compStart: 0, compEnd: 1, sourceStart: 0, factor: 1),
                                                       Entry(compStart: 1, compEnd: 3, sourceStart: 2, factor: 1)])
        XCTAssertEqual(events.map(\.effect), [.release])
        XCTAssertEqual(times(events), [1.5])
    }

    func testAHeldFrameIsSilent() {
        // Clicked exactly where the picture is held: heard when it moves on.
        let events = SoundEffectEvent.events(clicks: [click(1)], keys: [],
                                             through: [Entry(compStart: 0, compEnd: 1, sourceStart: 0, factor: 1),
                                                       Entry(compStart: 1, compEnd: 3, sourceStart: 1, factor: 0),
                                                       Entry(compStart: 3, compEnd: 5, sourceStart: 1, factor: 1)])
        XCTAssertEqual(times(events), [3])
    }

    func testFastTypingDoesNotRattleInSpedUpVideo() {
        let keys = (0..<80).map { Double($0) * 0.1 }
        let events = SoundEffectEvent.events(clicks: [], keys: keys, through: [Entry(compStart: 0, compEnd: 1, sourceStart: 0, factor: 8)])
        XCTAssertLessThan(events.count, 34)
        XCTAssertGreaterThan(events.count, 20)
        for (previous, next) in zip(events, events.dropFirst()) { XCTAssertGreaterThanOrEqual(next.frame - previous.frame, 720) }
    }

    func testCuttingSomethingElseOutLeavesTheOthersAsTheyWere() {
        let keys = (0..<20).map { Double($0) * 0.2 }
        let all = SoundEffectEvent.events(clicks: [], keys: keys, through: [Entry(compStart: 0, compEnd: 4, sourceStart: 0, factor: 1)])
        let cut = SoundEffectEvent.events(clicks: [], keys: keys, through: [Entry(compStart: 0, compEnd: 1, sourceStart: 3, factor: 1)])
        XCTAssertEqual(cut.map(\.version), all.suffix(cut.count).map(\.version))
        XCTAssertFalse(zip(all, all.dropFirst()).contains { $0.version == $1.version }, "no stroke sounds like the last")
    }

    // MARK: Settings

    func testALookSavedElsewhereOpens() throws {
        func style(_ json: String) throws -> VideoSoundEffectsStyle {
            try JSONDecoder().decode(VideoLook.self, from: Data(json.utf8)).soundEffects
        }
        // Saved before there were any: they stay off.
        let older = try style("{}")
        XCTAssertFalse(older.clicks || older.keys)
        XCTAssertEqual(older.volume, 1)
        XCTAssertEqual(try style(#"{"soundEffects": "loud"}"#), older)
        let damaged = try style(#"{"soundEffects": {"clicks": true, "keys": 3, "volume": 50}}"#)
        XCTAssertTrue(damaged.clicks)
        XCTAssertFalse(damaged.keys)
        XCTAssertEqual(damaged.volume, 2)
    }

    // MARK: The file

    func testAnHourIsWrittenAtOnce() throws {
        let rate = SoundEffect.sampleRate
        let events = (0..<1_000).map { SoundEffectEvent(frame: $0 * 36 * rate / 10 + 5, effect: .press, version: $0 % SoundEffect.versions) }
        let started = Date()
        let file = try SoundEffectsFile(events, frames: 3_600 * rate)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "less than half a second when the Mac isn't busy")
        let track = try XCTUnwrap(AVURLAsset(url: file.url).tracks(withMediaType: .audio).first)
        XCTAssertEqual(track.timeRange.duration.seconds, 3_600, accuracy: 0.001)
        XCTAssertEqual(track.naturalTimeScale, 24_000)
        // The last one is where it belongs.
        let written = try AVAudioFile(forReading: file.url)
        written.framePosition = AVAudioFramePosition(events[999].frame) - 100
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: written.processingFormat, frameCapacity: 400))
        try written.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        XCTAssertEqual((0..<100).map { abs(samples[$0]) }.max(), 0)
        XCTAssertGreaterThan((100..<200).map { abs(samples[$0]) }.max() ?? 0, 0.05)
    }

    func testSoundsThatOverlapAddUp() throws {
        // The third one begins in one block of the file and ends in the next.
        let length = 300_000
        let events = [SoundEffectEvent(frame: 1_000, effect: .key, version: 0), SoundEffectEvent(frame: 1_900, effect: .press, version: 1),
                      SoundEffectEvent(frame: 261_900, effect: .key, version: 2), SoundEffectEvent(frame: length - 500, effect: .key, version: 3)]
        let file = try SoundEffectsFile(events, frames: length)
        var expected = [Float](repeating: 0, count: length)
        for event in events {
            for (index, sample) in event.effect.samples(version: event.version).enumerated() where event.frame + index < expected.count {
                expected[event.frame + index] += Float(sample) / 32_768
            }
        }
        let written = try AVAudioFile(forReading: file.url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: written.processingFormat, frameCapacity: AVAudioFrameCount(length + 10)))
        try written.read(into: buffer)
        XCTAssertEqual(buffer.frameLength, AVAudioFrameCount(length))
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        XCTAssertLessThan((0..<length).map { abs(samples[$0] - expected[$0]) }.max() ?? 1, 0.000_1)
        XCTAssertEqual(written.fileFormat.sampleRate, 24_000)
    }
}

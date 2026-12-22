import AVFoundation
import XCTest

/// What the recognizers get to hear, and when.
@MainActor
final class SpeechSoundTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private static let rate = 16_000

    private func read(_ sound: SpeechSound, rate: Int = rate) throws -> (samples: [Float], levels: [Float], duration: Double) {
        let reader = try SpeechSoundReader(sound, sampleRate: rate)
        var samples: [Float] = []
        while let next = try reader.next() {
            XCTAssertLessThanOrEqual(next.count, 2 * rate, "never much at a time")
            samples += next
            XCTAssertEqual(reader.position, samples.count)
        }
        return (samples, reader.levels, reader.duration)
    }

    /// How loud a tone is in a part of a sound.
    private func level(_ frequency: Double, _ samples: [Float], _ range: ClosedRange<Double>, rate: Int = rate) -> Double {
        let part = samples[Int(range.lowerBound * Double(rate))..<Int(range.upperBound * Double(rate))].map(Double.init)
        return AudioTones.goertzelAmplitude(part, frequency: frequency, sampleRate: Double(rate))
    }

    /// The first sample that is louder than a tenth of a tone.
    private func start(_ samples: [Float], from: Double = 0) -> Double? {
        samples.indices.dropFirst(Int(from * Double(Self.rate))).first { abs(samples[$0]) > 0.03 }.map { Double($0) / Double(Self.rate) }
    }

    func testHearsTheMicrophoneAndNotTheMac() async throws {
        let take = try await StudioAudioFixture.take(in: directory, seconds: 1.5, microphone: StudioAudioFixture.tone(440), system: StudioAudioFixture.tone(1_000))
        let microphone = try read(SpeechSound(url: take)).samples
        XCTAssertEqual(level(440, microphone, 0.3...1.3), 0.3, accuracy: 0.02)
        XCTAssertLessThan(level(1_000, microphone, 0.3...1.3), 0.003)
        // The Mac's own sound is the second track, in stereo.
        let system = try read(SpeechSound(url: take, track: 1)).samples
        XCTAssertEqual(level(1_000, system, 0.3...1.3), 0.3, accuracy: 0.02)
        XCTAssertLessThan(level(440, system, 0.3...1.3), 0.003)
        XCTAssertThrowsError(try SpeechSoundReader(SpeechSound(url: take, track: 2), sampleRate: Self.rate)) {
            guard case SpeechSoundError.noSound = $0 else { return XCTFail("\($0)") }
        }
    }

    func testVideoWithoutSound() async throws {
        let silent = try await StudioAudioFixture.take(in: directory, seconds: 0.5, microphone: nil)
        XCTAssertThrowsError(try SpeechSoundReader(SpeechSound(url: silent), sampleRate: Self.rate)) {
            guard case SpeechSoundError.noSound = $0 else { return XCTFail("\($0)") }
        }
    }

    func testSilenceBeforeALateSoundCounts() async throws {
        let url = directory.appendingPathComponent("late.mov")
        try await StudioAudioFixture.write([(StudioAudioFixture.tone(500), 2.5, 1)], to: url)
        let (samples, levels, duration) = try read(SpeechSound(url: url))
        XCTAssertEqual(duration, 3.5, accuracy: 0.001)
        XCTAssertEqual(Double(samples.count) / Double(Self.rate), 3.5, accuracy: 0.002)
        XCTAssertEqual(try XCTUnwrap(start(samples)), 2.5, accuracy: 0.002)
        XCTAssertEqual(try XCTUnwrap(levels.firstIndex { $0 > 0.01 }), 250, accuracy: 1)
    }

    func testHoleInATrackIsSilence() async throws {
        let url = directory.appendingPathComponent("hole.mov")
        try await writeWithHole(to: url)
        let samples = try read(SpeechSound(url: url)).samples
        XCTAssertEqual(try XCTUnwrap(start(samples)), 0, accuracy: 0.002)
        XCTAssertEqual(level(500, samples, 0.2...0.8), 0.3, accuracy: 0.02)
        XCTAssertLessThan(level(500, samples, 1.2...3.8), 0.001)
        XCTAssertEqual(try XCTUnwrap(start(samples, from: 1.5)), 4, accuracy: 0.002)
        XCTAssertEqual(Double(samples.count) / Double(Self.rate), 5, accuracy: 0.002)
    }

    /// A second of sound, three of nothing, another second.
    private func writeWithHole(to url: URL) async throws {
        try await StudioAudioFixture.write([(StudioAudioFixture.tone(500), 0, 2)], to: url)
        let movie = AVMutableMovie(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        movie.insertEmptyTimeRange(CMTimeRange(start: CMTime(value: 1, timescale: 1), duration: CMTime(value: 3, timescale: 1)))
        try movie.writeHeader(to: url, fileType: .mov, options: .addMovieHeaderToDestination)
    }

    /// A track without a voice is not listened to at all. One with a voice says so
    /// as soon as it is heard.
    func testWhetherThereIsAnythingToHear() async throws {
        let url = directory.appendingPathComponent("sound.wav"), tone = StudioAudioFixture.tone(300)
        func room(_ time: Double) -> Float { 0.0004 * Float(sin(2 * .pi * 170 * time) + sin(2 * .pi * 1_130 * time)) }
        let sounds: [(name: String, sound: (Double) -> Float, isSilent: Bool)] = [
            ("nothing", { _ in 0 }, true),
            ("a quiet room", room, true),
            ("early on", { room($0) + ((3...4).contains($0) ? tone($0) : 0) }, false),
            ("where two minutes meet", { room($0) + ((59.8...60.3).contains($0) ? tone($0) : 0) }, false),
            ("at the very end", { room($0) + ($0 > 124 ? tone($0) : 0) }, false),
        ]
        for (name, sound, isSilent) in sounds {
            try StudioAudioFixture.write(sound, seconds: 125, rate: 16_000, to: url)
            let found = try await SystemSpeech().isSilent(SpeechSound(url: url))
            XCTAssertEqual(found, isSilent, name)
        }
    }

    func testEveryRateKeepsTheTimes() throws {
        for own in [8_000.0, 22_050, 44_100, 48_000, 96_000] {
            for wanted in [16_000, 22_050, 48_000] {
                let url = directory.appendingPathComponent("\(own)-\(wanted).caf")
                try StudioAudioFixture.write({ $0 >= 1.25 && $0 < 2 ? StudioAudioFixture.tone(1_000)($0) : 0 }, seconds: 3, rate: own, to: url)
                let (samples, levels, _) = try read(SpeechSound(url: url), rate: wanted)
                let name = "\(own) Hz as \(wanted) Hz"
                XCTAssertEqual(Double(samples.count) / Double(wanted), 3, accuracy: 0.002, name)
                XCTAssertEqual(levels.count, 300, accuracy: 1, name)
                XCTAssertEqual(level(1_000, samples, 1.3...1.9, rate: wanted), 0.3, accuracy: 0.02, name)
                XCTAssertEqual(try XCTUnwrap(levels.firstIndex { $0 > 0.01 }), 125, accuracy: 1, name)
                XCTAssertEqual(try XCTUnwrap(levels.lastIndex { $0 > 0.01 }), 199, accuracy: 1, name)
            }
        }
    }

    func testPartOfAFile() throws {
        // A voice-over of which the first 1.2 s are skipped.
        let url = directory.appendingPathComponent("voice.wav")
        try StudioAudioFixture.write({ StudioAudioFixture.tone($0 < 1.5 ? 500 : 900)($0) }, seconds: 4, rate: 44_100, to: url)
        let (samples, _, duration) = try read(SpeechSound(url: url, range: 1.2...2.4))
        XCTAssertEqual(duration, 1.2, accuracy: 0.001)
        XCTAssertEqual(Double(samples.count) / Double(Self.rate), 1.2, accuracy: 0.002)
        XCTAssertEqual(level(500, samples, 0.05...0.25), 0.3, accuracy: 0.03)
        XCTAssertLessThan(level(500, samples, 0.35...1.15), 0.01)
        XCTAssertEqual(level(900, samples, 0.35...1.15), 0.3, accuracy: 0.02)
        // It can end after its file does.
        XCTAssertEqual(try read(SpeechSound(url: url, range: 3.5...9)).duration, 0.5, accuracy: 0.001)
    }

    func testHumIsQuieterThanAVoice() throws {
        let url = directory.appendingPathComponent("hum.caf")
        try StudioAudioFixture.write({ $0 < 1 ? StudioAudioFixture.tone(50, 0.2)($0) : StudioAudioFixture.tone(2_000, 0.05)($0) }, seconds: 2, to: url)
        let levels = try read(SpeechSound(url: url)).levels
        XCTAssertLessThan(try XCTUnwrap(levels[10..<90].max()) * 1.5, try XCTUnwrap(levels[110..<190].min()))
    }

    // MARK: Files for the older recognizer

    func testChunksFollowEachOther() throws {
        let url = directory.appendingPathComponent("talk.caf"), folder = directory.appendingPathComponent("chunks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A hundredth louder every second, so that nothing can be missing.
        try StudioAudioFixture.write({ StudioAudioFixture.tone(1_000, 0.1 + 0.05 * Float($0.rounded(.down)))($0) }, seconds: 5.3, to: url)
        let chunks = try SpeechChunks(SpeechSound(url: url), length: 2, folder: folder)
        XCTAssertEqual(chunks.duration, 5.3, accuracy: 0.001)
        var all: [Float] = [], places: [(start: Double, length: Double)] = []
        while let chunk = try chunks.next() {
            places.append((chunk.start, chunk.length))
            let file = try AVAudioFile(forReading: chunk.url)
            XCTAssertEqual(file.fileFormat.sampleRate, 16_000)
            XCTAssertEqual(file.fileFormat.channelCount, 1)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            all += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        }
        XCTAssertEqual(places.map(\.start), [0, 2, 4])
        for (place, length) in zip(places, [2, 2, 1.3]) { XCTAssertEqual(place.length, length, accuracy: 0.002) }
        let whole = try read(SpeechSound(url: url)).samples
        XCTAssertEqual(all.count, whole.count)
        XCTAssertLessThan(zip(all, whole).map { abs($0 - $1) }.max() ?? 1, 0.0001)
        XCTAssertNil(try chunks.next())
    }
}

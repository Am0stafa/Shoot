import AVFoundation
import QuartzCore
import XCTest

/// The preview's playhead keeps time with its sound.
///
/// It didn't on macOS 27 with a processing tap on the mix of all sounds: after
/// a seek the player's clock ran ahead by what it had played before, up to
/// seconds, and then stood still until the sound was there. It was seen with
/// AirPods and never with a Mac's own speakers, so the clock alone proves little
/// where the tests run. That there is no tap is checked as well.
@MainActor
final class VideoPreviewClockTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var playback: VideoEditorPlayback!
    private var edits = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let movie = try await StudioAudioFixture.take(in: directory, seconds: 8, microphone: StudioAudioFixture.tone(440, 0.2),
                                                      system: StudioAudioFixture.tone(880, 0.2))
        document = try await StudioAudioFixture.document(for: movie, in: directory)
        // Nobody hears 1 %. Without any sound a player keeps time by itself.
        document.edit([.segments, .render, .timing]) {
            $0.audio.microphoneVolume = 0.01
            $0.audio.systemVolume = 0.01
            $0.texts = [VideoTextSegment(startTime: 2, endTime: 3)]
        }
        playback = VideoEditorPlayback(document: document)
        for _ in 0..<1500 where playback.player.currentItem?.status != .readyToPlay { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(playback.player.currentItem?.status, .readyToPlay)
    }

    override func tearDown() async throws {
        playback?.tearDown()
        document?.saveNow(synchronously: true)
        playback = nil
        document = nil
        try FileManager.default.removeItem(at: directory)
    }

    /// Every edit gives the player its volumes again.
    private func edit() {
        edits += 1
        document.edit([.segments, .render]) { $0.texts[0].text = "\(self.edits)" }
    }

    private func rest(at time: Double) async throws {
        playback.pause()
        edit()
        playback.seek(toComposition: time)
        for _ in 0..<500 where abs(playback.player.currentTime().seconds - time) > 0.01 { try await Task.sleep(nanoseconds: 20_000_000) }
        try await Task.sleep(nanoseconds: 200_000_000)
    }

    /// Lets it play and checks that the playhead never gets further in a
    /// moment than time has passed.
    private func watch(_ name: String, for seconds: Double, line: UInt = #line) async throws {
        var last = (host: CACurrentMediaTime(), time: playback.player.currentTime().seconds), lead = 0.0
        let end = last.host + seconds
        while last.host < end {
            try await Task.sleep(nanoseconds: 10_000_000)
            let now = (host: CACurrentMediaTime(), time: playback.player.currentTime().seconds), rate = Double(playback.player.rate)
            lead = max(lead, (now.time - last.time) * (rate < 0 ? -1 : 1) - (now.host - last.host) * abs(rate))
            last = now
        }
        XCTAssertLessThan(lead, 0.35, "\(name): seconds ahead", line: line)
    }

    private func checkThatNothingTapsTheSound(line: UInt = #line) throws {
        let mix = try XCTUnwrap(playback.player.currentItem?.audioMix, "the volumes are in it", line: line)
        XCTAssertTrue(mix.inputParameters.allSatisfy { $0.audioTapProcessor == nil }, line: line)
    }

    func testThePlayheadKeepsTimeWithItsSound() async throws {
        try checkThatNothingTapsTheSound()
        var rounds = 0
        playback.onLoop = { rounds += 1 }
        for _ in 0..<2 {
            document.select(.text(document.project.texts[0].id))
            playback.loops = true
            rounds = 0
            try await rest(at: 2)
            playback.play()
            try await watch("a loop", for: 3)
            XCTAssertGreaterThanOrEqual(rounds, 1)
            playback.loops = false
            document.select(nil)
            try await rest(at: 5)
            playback.play()
            try await watch("a start after a loop", for: 0.7)
            playback.seek(toComposition: 1)
            try await watch("a click while it plays", for: 0.7)
            edit()
            try await watch("an edit while it plays", for: 0.5)
            for rate in [2, 4] as [Float] {
                playback.shuttle(at: rate)
                try await watch("L at \(rate)×", for: 0.4)
            }
            try await rest(at: 7)
            for rate in [-1, -4] as [Float] {
                playback.shuttle(at: rate)
                try await watch("J at \(rate)×", for: 0.5)
            }
        }
        playback.pause()
        try checkThatNothingTapsTheSound()
    }
}

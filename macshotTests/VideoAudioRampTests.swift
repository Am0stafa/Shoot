import AVFoundation
import XCTest

/// How loud each sound of an edit is planned to be, moment by moment.
@MainActor
final class VideoAudioRampTests: XCTestCase {
    private typealias Source = VideoCompositionBuilder.SoundTrack.Source

    private func project() -> VideoProject { VideoProject(sourceDuration: 20, look: VideoLook()) }

    private func clip(_ kind: VideoAudioClip.Kind = .music, volume: Double = 1, fadeIn: Double = 0, fadeOut: Double = 0,
                      ducks: Bool = false) -> VideoAudioClip {
        VideoAudioClip(kind: kind, fileName: "a.m4a", displayName: "a", startTime: 0, duration: 10, mediaDuration: 10,
                       volume: volume, fadeIn: fadeIn, fadeOut: fadeOut, ducks: ducks)
    }

    private func value(_ ramps: [VolumeCurve.Ramp], at time: Double) -> Double {
        guard let ramp = ramps.last(where: { $0.start <= time }) else { return ramps.first?.from ?? 1 }
        guard time < ramp.end else { return ramp.to }
        return ramp.from + (ramp.to - ramp.from) * (time - ramp.start) / (ramp.end - ramp.start)
    }

    func testMutingSilencesTheRecordingOnly() {
        let project = project(), music = clip(volume: 0.5)
        project.muted = true
        project.audio.microphoneVolume = 2
        project.audioClips = [music]
        let timeline = VideoAudioMix.Timeline(edit: 0...20, clips: [music.id: 0...10])
        for index in 0..<2 {
            let ramps = VideoAudioMix.ramps(for: .recording(index: index, count: 2), in: project, timeline: timeline)
            XCTAssertEqual(value(ramps, at: 5), 0)
        }
        XCTAssertEqual(value(VideoAudioMix.ramps(for: .clip(music.id), in: project, timeline: timeline), at: 5), 0.5)
    }

    /// Everything that shapes one sound at once, on the preview's clock,
    /// where the edit starts late and ends early.
    func testVolumesFadesAndDuckingMultiply() {
        let project = project(), music = clip(volume: 1.5, fadeIn: 2, fadeOut: 4, ducks: true)
        project.fadeIn = 1
        project.fadeOut = 2
        project.audio.duckAmount = 0.6
        project.audioClips = [music]
        let timeline = VideoAudioMix.Timeline(edit: 3...18, clips: [music.id: 3...16],
                                              speech: SpeechDetector.duckCurve(for: [8...9]))
        let ramps = VideoAudioMix.ramps(for: .clip(music.id), in: project, timeline: timeline)
        func expected(_ time: Double) -> Double {
            let own = min(1, (time - 3) / 2) * min(1, (16 - time) / 4)
            let whole = min(1, time - 3) * min(1, (18 - time) / 2)
            let speech = time < 7.8 || time > 9.6 ? 0 : time < 8 ? (time - 7.8) / 0.2 : time < 9 ? 1 : (9.6 - time) / 0.6
            return 1.5 * own * whole * (1 - speech * 0.6)
        }
        for time in stride(from: 3.0, through: 16, by: 0.05) {
            XCTAssertEqual(value(ramps, at: time), expected(time), accuracy: 0.004, "at \(time)")
        }
        XCTAssertEqual(ramps.first?.start, 3)
        XCTAssertEqual(ramps.last?.end, 16)
        for (ramp, next) in zip(ramps, ramps.dropFirst()) { XCTAssertEqual(ramp.end, next.start) }
        // The recording fades with the edit and ignores everything else.
        let recording = VideoAudioMix.ramps(for: .recording(index: 0, count: 1), in: project, timeline: timeline)
        for (time, volume) in [(3.0, 0.0), (3.5, 0.5), (8.5, 1), (17, 0.5), (18, 0)] {
            XCTAssertEqual(value(recording, at: time), volume, accuracy: 0.000_1, "at \(time)")
        }
    }

    func testOnlyMusicThatWasAskedToMakesWay() {
        let project = project(), quiet = clip(ducks: true), steady = clip(), voice = clip(.voiceover, ducks: true)
        project.audioClips = [quiet, steady, voice]
        let plays = 0.0...10.0
        let timeline = VideoAudioMix.Timeline(edit: 0...20, clips: [quiet.id: plays, steady.id: plays, voice.id: plays],
                                              speech: SpeechDetector.duckCurve(for: [4...6]))
        func volume(_ clip: VideoAudioClip) -> Double {
            value(VideoAudioMix.ramps(for: .clip(clip.id), in: project, timeline: timeline), at: 5)
        }
        XCTAssertEqual(volume(quiet), 0.3, accuracy: 0.000_1)
        XCTAssertEqual(volume(steady), 1)
        XCTAssertEqual(volume(voice), 1)
    }

    /// Two hours of talking with music under it: the mix is made on every step
    /// of a slider, so it must not take long, and AVFoundation must have
    /// understood it.
    func testAMixForALongTalkIsQuickAndExact() throws {
        let project = project(), music = clip(ducks: true)
        project.audioClips = [music]
        let speech = (0..<1_200).map { Double($0) * 6...Double($0) * 6 + 3 }
        let timeline = VideoAudioMix.Timeline(edit: 0...7_200, clips: [music.id: 0...7_200], speech: SpeechDetector.duckCurve(for: speech))
        let composition = AVMutableComposition()
        let track = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        let began = ProcessInfo.processInfo.systemUptime
        let mix = try XCTUnwrap(VideoAudioMix.make(for: [.init(track: track, source: .clip(music.id))], project: project, timeline: timeline))
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 0.6)
        let parameters = try XCTUnwrap(mix.inputParameters.first)
        let ramps = VideoAudioMix.ramps(for: .clip(music.id), in: project, timeline: timeline)
        var random = SeededGenerator(seed: 5)
        for _ in 0..<300 {
            let time = Double.random(in: 0..<7_200, using: &random)
            var start: Float = 0, end: Float = 0, range = CMTimeRange.zero
            XCTAssertTrue(parameters.getVolumeRamp(for: CMTime(seconds: time, preferredTimescale: 48_000), startVolume: &start,
                                                   endVolume: &end, timeRange: &range))
            let length = range.duration.isNumeric ? range.duration.seconds : 0
            let set = length > 0 ? Double(start) + Double(end - start) * min(1, max(0, (time - range.start.seconds) / length)) : Double(end)
            XCTAssertEqual(set, value(ramps, at: time), accuracy: 0.001, "at \(time)")
        }
    }
}

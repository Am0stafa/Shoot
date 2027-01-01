import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Sounds, inserts, camera layouts and markers: the project file, the
/// timeline lanes and the shared media import.
final class VideoStudioItemsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func project(duration: Double = 20) -> VideoProject { VideoProject(sourceDuration: duration, look: VideoLook()) }

    // MARK: Project file

    func testNewItemsSurviveAProjectRoundTrip() throws {
        let project = project()
        let insert = VideoInsertSegment(kind: .clip, atTime: 4, duration: 2.5, fileName: "insert-1.mov", displayName: "Demo.mov",
                                        mediaStart: 1, mediaDuration: 9, mediaSize: CGSize(width: 1920, height: 1080),
                                        fit: .fill, volume: 0.5, transition: 0.8)
        let card = VideoInsertSegment(kind: .card, atTime: 0, duration: 3)
        card.card.title = "Shoot"
        card.card.subtitle = "A tour"
        card.card.usesProjectBackground = false
        let clip = VideoAudioClip(kind: .music, fileName: "sound-1.m4a", displayName: "Song.m4a", startTime: 1, duration: 12,
                                  mediaStart: 3, mediaDuration: 60, volume: 0.4, fadeIn: 1, fadeOut: 2, loops: true, ducks: true)
        project.inserts = [insert, card]
        project.audioClips = [clip]
        project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 2, endTime: 6, layout: .sideBySide, transition: 0.2)]
        project.markers = [VideoMarker(time: 5, title: "Setup")]
        project.audio.microphoneVolume = 1.4
        project.audio.cleansMicrophone = true
        project.fadeIn = 0.5
        project.fadeOut = 1.5
        let copy = try XCTUnwrap(project.copy())
        XCTAssertEqual(copy.encoded(), project.encoded(), "a second generation is identical")
        XCTAssertEqual(copy.inserts.map(\.atTime), [4, 0])
        XCTAssertEqual(copy.inserts[0].fileName, "insert-1.mov")
        XCTAssertEqual(copy.inserts[0].transition, 0.8)
        XCTAssertEqual(copy.inserts[0].fit, .fill)
        XCTAssertEqual(copy.inserts[1].card, card.card)
        XCTAssertEqual(copy.audioClips[0].volume, 0.4)
        XCTAssertTrue(copy.audioClips[0].loops && copy.audioClips[0].ducks)
        XCTAssertEqual(copy.cameraLayouts[0].layout, .sideBySide)
        XCTAssertEqual(copy.markers, project.markers)
        XCTAssertEqual(copy.audio, project.audio)
        XCTAssertEqual(copy.fadeIn, 0.5)
        XCTAssertEqual(copy.fadeOut, 1.5)
    }

    func testAProjectFromBeforeTheseItemsOpensUnchanged() throws {
        let json = #"{"version":1,"sourceDuration":20,"trimStart":1,"trimEnd":19,"muted":false}"#
        let project = try XCTUnwrap(VideoProject.decode(Data(json.utf8)))
        XCTAssertEqual(project.trimStart, 1)
        XCTAssertTrue(project.inserts.isEmpty && project.audioClips.isEmpty && project.cameraLayouts.isEmpty && project.markers.isEmpty)
        XCTAssertEqual(project.audio, VideoAudioSettings())
        XCTAssertFalse(project.audio.changesSound)
        XCTAssertEqual(project.fadeIn, 0)
        XCTAssertEqual(project.fadeOut, 0)
    }

    func testDamagedValuesAreRepairedInsteadOfLosingTheProject() throws {
        let json = #"""
        {"version":1,"sourceDuration":10,"trimStart":0,"trimEnd":10,"fadeIn":99,"fadeOut":"later",
         "audio":{"microphoneVolume":50,"systemVolume":-1},
         "inserts":[{"kind":"hologram","atTime":2},{"kind":"clip","atTime":3},{"kind":"picture","atTime":99,"fileName":"a.png"},
                    {"kind":"picture","atTime":10,"fileName":"outro.png","duration":-5,"transition":40}],
         "audioClips":[{"fileName":"","startTime":1},{"fileName":"a.m4a","startTime":-4},
                       {"fileName":"b.m4a","startTime":2,"mediaDuration":4,"volume":9}],
         "cameraLayouts":[{"startTime":5,"endTime":2},{"startTime":8,"endTime":40,"layout":"upside-down"}],
         "markers":[{"title":"no time"},{"time":7},{"time":3,"title":"first"}]}
        """#
        let project = try XCTUnwrap(VideoProject.decode(Data(json.utf8)))
        XCTAssertEqual(project.fadeIn, VideoProject.maxFade)
        XCTAssertEqual(project.fadeOut, 0)
        XCTAssertEqual(project.audio.microphoneVolume, 2)
        XCTAssertEqual(project.audio.systemVolume, 0)
        // An unknown kind becomes a card; a clip without a file and a moment
        // past the end are dropped; the very end is an outro.
        XCTAssertEqual(project.inserts.map(\.atTime), [2, 10])
        XCTAssertEqual(project.inserts.map(\.kind), [.card, .picture])
        XCTAssertEqual(project.inserts[1].duration, VideoInsertSegment.minDuration)
        XCTAssertEqual(project.inserts[1].transition, VideoInsertSegment.maxTransition)
        XCTAssertEqual(project.audioClips.map(\.fileName), ["b.m4a"])
        XCTAssertEqual(project.audioClips[0].volume, 2)
        XCTAssertEqual(project.audioClips[0].duration, 4, "a clip without a length plays its file")
        XCTAssertEqual(project.cameraLayouts.map(\.endTime), [10])
        XCTAssertEqual(project.cameraLayouts[0].layout, .fullScreen)
        XCTAssertEqual(project.markers.map(\.time), [3, 7])
    }

    func testEditsCountMarkersDoNot() {
        let base = project()
        base.markers = [VideoMarker(time: 3)]
        XCTAssertFalse(base.hasEdits, "a marker changes nothing in the file")
        for change: (VideoProject) -> Void in [
            { $0.inserts = [VideoInsertSegment(kind: .card, atTime: 1, duration: 1)] },
            { $0.audioClips = [VideoAudioClip(kind: .voiceover, fileName: "a.m4a", displayName: "a", startTime: 0, duration: 1, mediaDuration: 1)] },
            { $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0, endTime: 1)] },
            { $0.audio.systemVolume = 0 }, { $0.fadeIn = 0.5 }, { $0.fadeOut = 0.5 },
        ] {
            let project = project()
            change(project)
            XCTAssertTrue(project.hasEdits)
        }
    }

    // MARK: Timeline

    func testOverlappingItemsStackIntoTheFewestRows() {
        func item(_ start: Double, _ end: Double) -> VideoTimelineView.Item {
            .init(selection: .audio(UUID()), lane: .audio, row: 0, start: start, end: end, title: "", color: .white)
        }
        var items = [item(5, 9), item(0, 4), item(3, 6), item(6, 8)]
        XCTAssertEqual(VideoTimelineView.stack(&items), 2)
        XCTAssertEqual(items.map(\.start), [0, 3, 5, 6])
        XCTAssertEqual(items.map(\.row), [0, 1, 0, 1], "a row is reused as soon as it is free")
        var none: [VideoTimelineView.Item] = []
        XCTAssertEqual(VideoTimelineView.stack(&none), 0)
    }

    func testLanesAppearWithTheirFirstItem() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        let timeline = VideoTimelineView(document: document)
        defer { timeline.tearDown() }
        timeline.setFrameSize(NSSize(width: 800, height: 400))
        XCTAssertEqual(timeline.visibleLanes.map(\.lane), [.zoom, .edits, .overlays])
        let before = timeline.intrinsicContentSize.height
        let clips = [0.0, 0.5].map {
            VideoAudioClip(kind: .music, fileName: "a.m4a", displayName: "Song", startTime: $0, duration: 1, mediaDuration: 1)
        }
        let marker = VideoMarker(time: 1, title: "Setup")
        document.edit([.segments, .render, .timing]) { project in
            project.audioClips = clips
            project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0, endTime: 1)]
            project.inserts = [VideoInsertSegment(kind: .card, atTime: 1, duration: 2)]
            project.markers = [marker]
        }
        timeline.rebuildItems()
        XCTAssertEqual(timeline.visibleLanes.map(\.lane), [.zoom, .edits, .overlays, .camera, .audio])
        XCTAssertEqual(timeline.visibleLanes.last?.rows, 2, "sounds that overlap get a row each")
        XCTAssertEqual(timeline.intrinsicContentSize.height - before,
                       3 * (VideoTimelineView.laneHeight + VideoTimelineView.laneGap), accuracy: 0.01)
        // Lanes never overlap, in the order the gutter lists them.
        let rects = timeline.laneLayout.map(\.1)
        for (upper, lower) in zip(rects, rects.dropFirst()) { XCTAssertLessThan(upper.maxY, lower.minY) }
        // Every new item can be selected and deleted, as one undo step.
        for selection: VideoSelection in [.audio(clips[0].id), .cameraLayout(document.project.cameraLayouts[0].id),
                                          .insert(document.project.inserts[0].id), .marker(marker.id)] {
            document.select(selection)
            XCTAssertEqual(document.selection, selection)
            let count = document.project.encoded().count
            document.deleteSelection()
            XCTAssertNil(document.selection)
            XCTAssertLessThan(document.project.encoded().count, count)
            document.undo()
            XCTAssertEqual(document.project.encoded().count, count)
        }
    }

    private func document() async throws -> VideoEditorDocument {
        let url = try await RecordingMediaFixture.mixedMovie(in: directory)
        let snapshot = try VideoSourceSnapshot.prepare(url: url, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"),
            cleanupQueue: DispatchQueue(label: "macshot.tests.studio-items"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        return VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                   externalProjectsRoot: directory.appendingPathComponent("projects"))
    }

    // MARK: Imported media

    func testFileNamesCannotLeaveTheProjectFolder() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        XCTAssertNotNil(document.projectMediaURL("insert-1.mov"))
        for name in ["", ".", "..", "../secret.mov", "/etc/hosts", "a/b.mov"] {
            XCTAssertNil(document.projectMediaURL(name), name)
        }
        let first = document.mediaImportDestination(prefix: "sound", extension: "", fallback: "m4a")
        XCTAssertEqual(first?.pathExtension, "m4a")
        XCTAssertNotEqual(first, document.mediaImportDestination(prefix: "sound", extension: "", fallback: "m4a"))
    }

    /// A 40×20 picture, red on the left and blue on the right.
    private func picture(orientation: CGImagePropertyOrientation) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 20, y: 0, width: 20, height: 20))
        let url = directory.appendingPathComponent("picture-\(orientation.rawValue).png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// Red, green and blue of one pixel, counted from the top left.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return Array(bytes.prefix(3))
    }

    func testAPhonePhotoIsPlacedUpright() async throws {
        let plain = try picture(orientation: .up)
        let plainInfo = try await VideoMediaInfo.read(plain)
        XCTAssertEqual(plainInfo.kind, .image)
        XCTAssertEqual(plainInfo.size, CGSize(width: 40, height: 20))
        // "Right": the sensor lay on its side; seen upright it is portrait.
        let phone = try picture(orientation: .right)
        let info = try await VideoMediaInfo.read(phone)
        XCTAssertEqual(info.size, CGSize(width: 20, height: 40))
        let image = try XCTUnwrap(VideoStillImage.load(phone))
        XCTAssertEqual([image.width, image.height], [20, 40])
        // Turned clockwise, the picture's left edge is now its top.
        let top = try pixel(image, 10, 5), bottom = try pixel(image, 10, 34)
        XCTAssertGreaterThan(top[0], 200, "\(top)")
        XCTAssertGreaterThan(bottom[2], 200, "\(bottom)")
    }

    func testAHugePhotoIsDecodedAtAUsefulSize() throws {
        let image = try XCTUnwrap(VideoStillImage.load(try picture(orientation: .up), maxPixel: 20))
        XCTAssertEqual([image.width, image.height], [20, 10])
        let whole = try XCTUnwrap(VideoStillImage.load(try picture(orientation: .up)))
        XCTAssertEqual([whole.width, whole.height], [40, 20], "a small picture is never enlarged")
    }

    func testMoviesSoundsAndOtherFilesAreToldApart() async throws {
        let movie = try await VideoMediaInfo.read(try await RecordingMediaFixture.mixedMovie(in: directory, frameCount: 30))
        XCTAssertEqual(movie.kind, .video)
        XCTAssertEqual(movie.size, CGSize(width: 64, height: 64))
        XCTAssertEqual(movie.duration, 1, accuracy: 0.05)
        XCTAssertTrue(movie.hasAudio)
        let wave = directory.appendingPathComponent("tone.wav")
        try autoreleasepool {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
            let file = try AVAudioFile(forWriting: wave, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
            buffer.frameLength = 24_000
            try file.write(from: buffer)
        }
        let sound = try await VideoMediaInfo.read(wave)
        XCTAssertEqual(sound.kind, .audio)
        XCTAssertEqual(sound.duration, 0.5, accuracy: 0.01)
        let text = directory.appendingPathComponent("notes.mov")
        try Data("not a movie".utf8).write(to: text)
        do {
            _ = try await VideoMediaInfo.read(text)
            XCTFail("a text file is not media")
        } catch {}
    }

    // MARK: Sharp texts under a zoom

    func testTextsAreRasterizedForTheClosestZoomTheyAppearIn() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        document.edit([.segments]) { project in
            project.zooms = [VideoZoomSegment(startTime: 0.8, endTime: 1.8, zoomLevel: 2, center: CGPoint(x: 0.5, y: 0.5),
                                              fadeIn: 0.1, fadeOut: 0.1)]
            project.texts = [VideoTextSegment(startTime: 0, endTime: 0.5, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)),
                             VideoTextSegment(startTime: 0.9, endTime: 1.7, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))]
            for text in project.texts { text.text = "Shoot" }
        }
        let planner = VideoRenderPlanner(document: document)
        let layout = try XCTUnwrap(planner.layout(for: document.project))
        let camera = CameraPathBuilder.build(zooms: [.init(start: 0.8, end: 1.8, level: 2, center: CGPoint(x: 0.5, y: 0.5),
                                                           follows: false, rampIn: 0.1, rampOut: 0.1)],
                                             layout: layout, cursor: nil, connect: true)
        XCTAssertEqual(camera.maximumZoom(from: 0, to: 0.5), 1)
        XCTAssertEqual(camera.maximumZoom(from: 0, to: 20), 2, accuracy: 0.01)
        XCTAssertEqual(camera.maximumZoom(from: 1.2, to: 1.3), 2, accuracy: 0.01)
        let texts = planner.textSnapshots(project: document.project, layout: layout, hidden: nil, camera: camera)
        XCTAssertEqual(texts.count, 2)
        XCTAssertEqual(texts[1].image.extent.width, 2 * texts[0].image.extent.width, accuracy: 1)
        XCTAssertEqual(texts[0].image.extent.width, layout.canvasRect(forContent: texts[0].rect).width, accuracy: 1)
    }

    func testSharpnessMovesInStepsAndStopsAtTheRenderCeiling() {
        let box = CGSize(width: 400, height: 100)
        XCTAssertEqual(VideoRenderPlanner.rasterScale(zoom: 1, size: box), 1)
        XCTAssertEqual(VideoRenderPlanner.rasterScale(zoom: 1.2, size: box), 1.5)
        XCTAssertEqual(VideoRenderPlanner.rasterScale(zoom: 1.21, size: box), 1.5, "dragging a level doesn't redraw at every tick")
        XCTAssertEqual(VideoRenderPlanner.rasterScale(zoom: 9, size: box), 4)
        XCTAssertEqual(VideoRenderPlanner.rasterScale(zoom: 4, size: CGSize(width: 2048, height: 1152)), 2)
        XCTAssertEqual(VideoRenderPlanner.rasterScale(zoom: 4, size: CGSize(width: 5000, height: 100)), 1)
    }
}

/// The exported sound follows the edit's mix.
final class VideoAudioMixExportTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func export(tracks: (AVAsset) -> [AVAssetTrack], volumes: [Float]) async throws -> AVAsset {
        let asset = AVURLAsset(url: try await RecordingMediaFixture.mixedMovie(in: directory))
        let audio = tracks(asset)
        let mix = AVMutableAudioMix()
        mix.inputParameters = zip(audio, volumes).map { track, volume in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(volume, at: .zero)
            return parameters
        }
        var request = VideoTranscoder.Request(
            asset: asset, videoTrack: try XCTUnwrap(asset.tracks(withMediaType: .video).first), audioTracks: audio,
            composition: nil, timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)),
            outputURL: directory.appendingPathComponent(UUID().uuidString + ".mp4"),
            videoSettings: VideoEncodingSettings.outputSettings(width: 64, height: 64, fps: 30, codec: .h264, quality: .medium),
            decodedSize: nil, outputTransform: .identity)
        request.audioMix = mix
        // `writing(to:)` builds a new request; the mix must come along.
        let copy = request.writing(to: request.outputURL)
        try await VideoTranscoder.export(copy)
        return AVURLAsset(url: copy.outputURL)
    }

    func testAMonoMicrophoneStaysMonoAndFollowsItsVolume() async throws {
        // The fixture's microphone is a 440 Hz tone at 0.3.
        let half = try await export(tracks: { [$0.tracks(withMediaType: .audio)[0]] }, volumes: [0.5])
        XCTAssertEqual(try half.tracks(withMediaType: .audio).map { try AudioTones.channels(of: $0) }, [1])
        XCTAssertEqual(try AudioTones.levels(in: half, frequencies: [440])[0][0], 0.15, accuracy: 0.03)
    }

    func testEachTrackHasItsOwnVolume() async throws {
        let mixed = try await export(tracks: { $0.tracks(withMediaType: .audio) }, volumes: [0, 1])
        XCTAssertEqual(mixed.tracks(withMediaType: .audio).count, 1)
        let levels = try AudioTones.levels(in: mixed, frequencies: [440, 880])
        XCTAssertLessThan(levels[0][0], 0.02, "the microphone is silent")
        XCTAssertGreaterThan(levels[0][1], 0.2, "the system audio is not")
    }
}

/// Which volume belongs to which sound.
final class VideoAudioMixPlanTests: XCTestCase {
    func testEachSoundFollowsItsOwnSetting() {
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        let clip = VideoAudioClip(kind: .music, fileName: "a.m4a", displayName: "a", startTime: 0, duration: 1, mediaDuration: 1, volume: 0.25)
        let insert = VideoInsertSegment(kind: .clip, atTime: 1, duration: 1, fileName: "b.mov", mediaDuration: 1, volume: 0.5)
        project.audioClips = [clip]
        project.inserts = [insert]
        project.audio.microphoneVolume = 1.5
        project.audio.systemVolume = 0.75
        XCTAssertEqual(VideoAudioMix.volume(of: .recording(index: 0, count: 2), in: project), 1.5)
        XCTAssertEqual(VideoAudioMix.volume(of: .recording(index: 1, count: 2), in: project), 0.75)
        XCTAssertEqual(VideoAudioMix.volume(of: .recording(index: 0, count: 1), in: project), 1.5)
        XCTAssertEqual(VideoAudioMix.volume(of: .clip(clip.id), in: project), 0.25)
        XCTAssertEqual(VideoAudioMix.volume(of: .insert(insert.id), in: project), 0.5)
        XCTAssertEqual(VideoAudioMix.volume(of: .effects, in: project), 1)
    }

    func testAnUntouchedRecordingNeedsNoMix() throws {
        let composition = AVMutableComposition()
        let track = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        let sounds = [VideoCompositionBuilder.SoundTrack(track: track, source: .recording(index: 0, count: 1))]
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        XCTAssertNil(VideoAudioMix.make(for: sounds, project: project))
        project.audio.microphoneVolume = 0.5
        let mix = try XCTUnwrap(VideoAudioMix.make(for: sounds, project: project))
        XCTAssertEqual(mix.inputParameters.map(\.trackID), [track.trackID])
    }
}

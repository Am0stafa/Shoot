import AVFoundation
import XCTest

/// The export menu and every output resolve the same intent against the
/// canvas that is open, so Save, Copy and Upload write exactly the size the
/// menu shows, on any take, padding or aspect.
@MainActor
final class VideoExportSettingsTests: XCTestCase {
    private let uncropped = CGRect(x: 0, y: 0, width: 1, height: 1)

    private func frame(padding: Double? = 0.08, aspect: VideoAspectRatio = .auto) -> VideoFrameStyle {
        var frame = VideoFrameStyle()
        if let padding { frame.enabled = true; frame.padding = padding }
        frame.aspect = aspect
        return frame
    }

    private func canvas(_ content: CGSize, _ frame: VideoFrameStyle) throws -> CGSize {
        try XCTUnwrap(VideoSceneGeometry.nativeCanvasSize(contentSize: content, crop: uncropped, frame: frame))
    }

    private func size(_ content: CGSize, _ frame: VideoFrameStyle, scale: CGFloat) throws -> CGSize {
        try XCTUnwrap(VideoSceneGeometry.layout(contentSize: content, crop: uncropped, frame: frame, scale: scale)).canvasSize
    }

    /// Each menu row: its intent, the size it renders, and its title.
    private func menu(_ content: CGSize, _ frame: VideoFrameStyle, pixelsPerPoint: CGFloat = 2,
                      gif: Bool = false) throws -> [(resolution: VideoExportResolution, size: CGSize, title: String)] {
        try VideoExportResolutionMenu.choices(canvas: canvas(content, frame), pixelsPerPoint: pixelsPerPoint,
                                              offersPointSize: gif).map { choice in
            let rendered = try size(content, frame, scale: choice.scale)
            return (choice.resolution, rendered, VideoExportResolutionMenu.title(for: choice.resolution, size: rendered))
        }
    }

    /// The size an export with `intent` writes on this canvas.
    private func export(_ intent: VideoExportResolution, _ content: CGSize, _ frame: VideoFrameStyle,
                        pixelsPerPoint: CGFloat = 2, gif: Bool = false) throws -> CGSize {
        let choice = try VideoExportResolutionMenu.choice(for: intent, canvas: canvas(content, frame),
                                                          pixelsPerPoint: pixelsPerPoint, offersPointSize: gif)
        return try size(content, frame, scale: choice.scale)
    }

    private func dimensions(_ size: CGSize) -> String { "\(Int(size.width)) × \(Int(size.height))" }

    // A full-screen 16-inch take, a 1200×750-pt window take and a small
    // region, with the recording default's 8% padding.
    private let fullScreen = CGSize(width: 3456, height: 2234)
    private let window = CGSize(width: 2400, height: 1500)
    private let region = CGSize(width: 1400, height: 900)

    func testEveryMenuRowIsTheSizeAnExportOfThatChoiceWrites() throws {
        for content in [fullScreen, window, region, CGSize(width: 1528, height: 928)] {
            for frame in [frame(), frame(padding: nil), frame(padding: 0.2, aspect: .wide16x9),
                          frame(padding: nil, aspect: .vertical9x16)] {
                for gif in [false, true] {
                    let rows = try menu(content, frame, gif: gif)
                    XCTAssertEqual(rows.first?.resolution, .original)
                    XCTAssertEqual(rows.first?.size, try size(content, frame, scale: 1))
                    XCTAssertEqual(Set(rows.map { dimensions($0.size) }).count, rows.count, "two rows show one size")
                    for row in rows {
                        XCTAssertTrue(row.title.hasPrefix(dimensions(row.size)), row.title)
                        // The intent a row stands for selects that row again.
                        XCTAssertEqual(try export(row.resolution, content, frame, gif: gif), row.size)
                        if case .longEdge(let pixels) = row.resolution {
                            XCTAssertEqual(Int(max(row.size.width, row.size.height)), pixels, "\(content) \(row.title)")
                        }
                    }
                    let sorted = rows.map { $0.size.width * $0.size.height }
                    XCTAssertEqual(sorted, sorted.sorted(by: >), "rows run from largest to smallest")
                }
            }
        }
    }

    func testFullScreenTakeMenuMatchesWhatSaveWrites() throws {
        let rows = try menu(fullScreen, frame())
        XCTAssertEqual(rows.map { dimensions($0.size) },
                       ["3812 × 2590", "2560 × 1740", "1920 × 1304", "1280 × 870", "960 × 652", "640 × 434"])
        XCTAssertEqual(try export(.longEdge(1920), fullScreen, frame()), CGSize(width: 1920, height: 1304))
    }

    /// The reported bug: 1920 picked on a full-screen take used to be stored
    /// as 0.5037 of that canvas, so a window take showed 1280 × 844 while
    /// Save wrote 1330 × 876.
    func testAChosenSizeMeansTheSameLongEdgeOnTheNextTake() throws {
        XCTAssertEqual(try export(.longEdge(1920), window, frame()), CGSize(width: 1920, height: 1264))
        XCTAssertTrue(try menu(window, frame()).contains { $0.resolution == .longEdge(1920) })
        // Padding and aspect changes keep the chosen long edge too.
        XCTAssertEqual(try export(.longEdge(1920), window, frame(padding: 0.3)).width, 1920)
        XCTAssertEqual(try export(.longEdge(1920), fullScreen, frame(aspect: .wide16x9)),
                       CGSize(width: 1920, height: 1080))
        XCTAssertEqual(try export(.longEdge(1920), CGSize(width: 2848, height: 1500), frame(padding: nil, aspect: .wide16x9)),
                       CGSize(width: 1920, height: 1080))
    }

    /// A size the canvas is too small for exports the Original, untouched,
    /// instead of a soft resample that the menu called "Original".
    func testASizeTheCanvasCannotOfferFallsBackToOriginal() throws {
        let small = CGSize(width: 1528, height: 928)
        XCTAssertFalse(try menu(small, frame(padding: nil)).contains { $0.resolution == .longEdge(2560) })
        let canvas = try canvas(small, frame(padding: nil))
        let choice = VideoExportResolutionMenu.choice(for: .longEdge(2560), canvas: canvas, pixelsPerPoint: 2,
                                                      offersPointSize: false)
        XCTAssertEqual(choice, VideoExportResolutionMenu.Choice(resolution: .original, scale: 1))
        XCTAssertEqual(try export(.longEdge(1280), small, frame(padding: nil)), CGSize(width: 1280, height: 776))
        // A long edge within 2% of the canvas's own is not worth a resample.
        XCTAssertFalse(try menu(CGSize(width: 1300, height: 800), frame(padding: nil)).contains { $0.resolution == .longEdge(1280) })
    }

    func testGIFDefaultsToTheOnScreenSizeCappedAt1280() throws {
        XCTAssertEqual(VideoExportSettings().gifResolution, .pointSize)
        XCTAssertEqual(VideoExportSettings().mp4Resolution, .original)
        // A 1000×600-pt Retina region: its own row, between 1280 and 960.
        let retina = CGSize(width: 2000, height: 1200)
        let rows = try menu(retina, frame(padding: nil), gif: true)
        XCTAssertEqual(rows.map(\.resolution), [.original, .longEdge(1920), .longEdge(1280), .pointSize,
                                               .longEdge(960), .longEdge(640)])
        XCTAssertEqual(try export(.pointSize, retina, frame(padding: nil), gif: true), CGSize(width: 1000, height: 600))
        // Larger than 1280 on screen: the 1280 row.
        XCTAssertEqual(try export(.pointSize, CGSize(width: 3024, height: 1964), frame(padding: nil), gif: true),
                       CGSize(width: 1280, height: 830))
        // On screen at exactly 1280: that row, never a duplicate.
        let exact = try menu(CGSize(width: 2560, height: 1600), frame(padding: nil), gif: true)
        XCTAssertFalse(exact.contains { $0.resolution == .pointSize })
        XCTAssertEqual(try export(.pointSize, CGSize(width: 2560, height: 1600), frame(padding: nil), gif: true),
                       CGSize(width: 1280, height: 800))
        // Not Retina (or unknown): the take is already at its on-screen size.
        XCTAssertEqual(try export(.pointSize, CGSize(width: 1000, height: 600), frame(padding: nil),
                                  pixelsPerPoint: 1, gif: true), CGSize(width: 1000, height: 600))
        // MP4 never offers it; a stray intent is the Original.
        XCTAssertFalse(try menu(retina, frame(padding: nil)).contains { $0.resolution == .pointSize })
        XCTAssertEqual(try export(.pointSize, retina, frame(padding: nil)), CGSize(width: 2000, height: 1200))
    }

    /// The cap is not only for Retina takes: a full-screen take on a 1x
    /// 2560×1440 display, or a file from elsewhere (no pointer data, so 1x),
    /// would otherwise default to a huge, slow GIF.
    func testTheOnScreenDefaultIsCappedForTakesThatAreNotRetina() throws {
        let display = CGSize(width: 2560, height: 1440)
        for density: CGFloat in [1, .nan, 0] {
            // With the recording look's 8% padding the canvas is ~2790 × 1670.
            XCTAssertEqual(try export(.pointSize, display, frame(), pixelsPerPoint: density, gif: true),
                           CGSize(width: 1280, height: 766), "\(density)")
            XCTAssertEqual(try export(.pointSize, CGSize(width: 1920, height: 1080), frame(padding: nil),
                                      pixelsPerPoint: density, gif: true), CGSize(width: 1280, height: 720), "\(density)")
            let rows = try menu(display, frame(), pixelsPerPoint: density, gif: true)
            XCTAssertFalse(rows.contains { $0.resolution == .pointSize }, "the 1280 row stands for it")
            XCTAssertTrue(rows.contains { $0.resolution == .longEdge(1280) })
        }
        // Barely over the cap: no 1280 row to resample to, so the take's own size.
        XCTAssertEqual(try export(.pointSize, CGSize(width: 1300, height: 800), frame(padding: nil),
                                  pixelsPerPoint: 1, gif: true), CGSize(width: 1300, height: 800))
    }

    /// The pop-up sends its action when the selected row is picked again.
    /// That must keep the intent the row stands for, or confirming GIF's
    /// default 1280 row would silently replace the on-screen default.
    func testPickingTheSelectedRowAgainKeepsWhatItStandsFor() throws {
        func pick(_ picked: VideoExportResolution, current: VideoExportResolution, on canvas: CGSize,
                  gif: Bool = true) -> VideoExportResolution {
            VideoExportResolutionMenu.intent(afterPicking: picked, current: current, canvas: canvas,
                                             pixelsPerPoint: 2, offersPointSize: gif)
        }
        let fullScreenCanvas = try canvas(CGSize(width: 3024, height: 1964), frame(padding: nil))
        XCTAssertEqual(VideoExportResolutionMenu.choice(for: .pointSize, canvas: fullScreenCanvas, pixelsPerPoint: 2,
                                                        offersPointSize: true).resolution, .longEdge(1280))
        XCTAssertEqual(pick(.longEdge(1280), current: .pointSize, on: fullScreenCanvas), .pointSize)
        // So a later 900×500-pt region still exports at its on-screen size.
        let regionCanvas = try canvas(CGSize(width: 1800, height: 1000), frame(padding: nil))
        XCTAssertEqual(VideoExportResolutionMenu.choice(for: .pointSize, canvas: regionCanvas, pixelsPerPoint: 2,
                                                        offersPointSize: true).resolution, .pointSize)
        // Any other row is a real choice.
        XCTAssertEqual(pick(.longEdge(960), current: .pointSize, on: fullScreenCanvas), .longEdge(960))
        XCTAssertEqual(pick(.original, current: .pointSize, on: fullScreenCanvas), .original)
        XCTAssertEqual(pick(.pointSize, current: .longEdge(960), on: regionCanvas), .pointSize)
        // A size this canvas is too small for shows as Original; confirming
        // it keeps the size for the next, larger take.
        let smallCanvas = try canvas(CGSize(width: 1528, height: 928), frame(padding: nil))
        XCTAssertEqual(pick(.original, current: .longEdge(2560), on: smallCanvas, gif: false), .longEdge(2560))
        XCTAssertEqual(pick(.longEdge(1280), current: .longEdge(2560), on: smallCanvas, gif: false), .longEdge(1280))
    }

    /// Saving copies the source when nothing would change it. Original is
    /// fitted to 4096 px and rounded to even pixels, so a source that isn't
    /// already that size renders: the file is always the size the menu shows.
    func testTheSourceIsCopiedOnlyWhenItIsWhatTheMenuShows() throws {
        let plain = VideoProject(sourceDuration: 2, look: VideoLook())
        func needsRender(_ source: CGSize, format: VideoExportSettings.Format = .mp4, quality: VideoQuality = .high,
                         scale: CGFloat = 1, project: VideoProject? = nil, drawsOverSource: Bool = false,
                         fileExtension: String = "mp4", codec: CMVideoCodecType? = kCMVideoCodecType_H264) throws -> Bool {
            let original = try size(source, frame(padding: nil), scale: 1)
            return VideoEditorExporter.needsRender(format: format, quality: quality, scale: scale, sourceSize: source,
                                                   originalSize: original, sourceFileExtension: fileExtension,
                                                   sourceCodec: codec, project: project ?? plain,
                                                   drawsOverSource: drawsOverSource, audioTrackCount: 1)
        }
        let take = CGSize(width: 3024, height: 1964)
        XCTAssertFalse(try needsRender(take), "an untouched take at Original High is copied as is")
        XCTAssertFalse(try needsRender(take, fileExtension: "MP4"), "an H.264 MP4 from elsewhere is copied too")
        // The copy lands in `name.mp4` and is pasted and uploaded as MP4, so
        // only a file that already is one is copied: a QuickTime movie, HEVC
        // or ProRes renders, even untouched at the defaults.
        XCTAssertTrue(try needsRender(take, fileExtension: "mov"), "a QuickTime movie was copied into an .mp4")
        XCTAssertTrue(try needsRender(take, codec: kCMVideoCodecType_HEVC), "HEVC was copied as is")
        XCTAssertTrue(try needsRender(take, fileExtension: "mov", codec: kCMVideoCodecType_AppleProRes422))
        XCTAssertTrue(try needsRender(take, codec: nil), "an unknown codec was copied as is")
        XCTAssertTrue(try needsRender(take, fileExtension: ""), "a file without an extension was copied as is")
        XCTAssertTrue(VideoEditorExporter.isH264MP4(fileExtension: "mp4", codec: kCMVideoCodecType_H264))
        XCTAssertFalse(VideoEditorExporter.isH264MP4(fileExtension: "mov", codec: kCMVideoCodecType_H264))
        // A 5K take: the menu's Original is 4096 × 2304, never the 5120 copy.
        XCTAssertEqual(try size(CGSize(width: 5120, height: 2880), frame(padding: nil), scale: 1),
                       CGSize(width: 4096, height: 2304))
        XCTAssertTrue(try needsRender(CGSize(width: 5120, height: 2880)))
        // An odd-sized file: the menu shows 1918 × 1078.
        XCTAssertTrue(try needsRender(CGSize(width: 1919, height: 1079)))
        // A rotated file's upright size can carry float noise; still the same size.
        XCTAssertFalse(try needsRender(CGSize(width: 1080.0000000000002, height: 1920)))

        XCTAssertTrue(try needsRender(take, format: .gif))
        XCTAssertTrue(try needsRender(take, quality: .medium))
        XCTAssertTrue(try needsRender(take, scale: 1280 / 3024))
        XCTAssertTrue(try needsRender(take, drawsOverSource: true))
        let trimmed = VideoProject(sourceDuration: 2, look: VideoLook())
        trimmed.trimStart = 0.5
        XCTAssertTrue(try needsRender(take, project: trimmed))
        XCTAssertTrue(VideoEditorExporter.needsRender(format: .mp4, quality: .high, scale: 1, sourceSize: take,
                                                      originalSize: nil, sourceFileExtension: "mp4",
                                                      sourceCodec: kCMVideoCodecType_H264, project: plain,
                                                      drawsOverSource: false, audioTrackCount: 1),
                      "no layout, no promise")
    }

    /// The copy is made only when it is what the settings ask for, whichever
    /// of them was changed.
    func testEverySettingDecidesWhetherTheSourceIsCopied() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory, frames: 6, tones: [440]), in: directory)
        let exporter = VideoEditorExporter(document: document)
        func renders(_ change: (inout VideoExportSettings) -> Void) -> Bool {
            var settings = VideoExportSettings()
            change(&settings)
            return exporter.needsRender(settings)
        }
        XCTAssertFalse(renders { _ in })
        // Another kind of file.
        for format in VideoExportFormat.allCases where format != .mp4 { XCTAssertTrue(renders { $0.format = format }, "\(format)") }
        // Frame rates: 60 would only repeat the take's 30.
        XCTAssertFalse(renders { $0.frameRate = .fixed(30) })
        XCTAssertFalse(renders { $0.frameRate = .fixed(60) })
        for rate in [25, 24] { XCTAssertTrue(renders { $0.frameRate = .fixed(rate) }, "\(rate) fps") }
        // Sizes: an exact one that is the take's own is no change.
        XCTAssertFalse(renders { $0.mp4Resolution = .exact(width: 320, height: 180) })
        XCTAssertFalse(renders { $0.mp4Resolution = .longEdge(1920) })
        for size in [(320, 320), (322, 180), (160, 90), (640, 360)] {
            XCTAssertTrue(renders { $0.mp4Resolution = .exact(width: size.0, height: size.1) }, "\(size)")
        }
        // A size limit the source keeps to is kept by the copy, whatever the
        // quality picked for exports without a limit.
        XCTAssertLessThan(document.fileSize, 1_000_000)
        XCTAssertFalse(renders { $0.sizeLimit = 1 })
        XCTAssertFalse(renders { $0.sizeLimit = 1; $0.quality = .low })
        XCTAssertTrue(renders { $0.quality = .low })
        // Settings of other formats mean nothing for an MP4.
        XCTAssertFalse(renders { $0.transparentBackground = true; $0.gifFPS = 10; $0.gifLoop = .once; $0.gifResolution = .longEdge(640) })
    }

    func testASourceOverTheSizeLimitIsNotCopied() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 1280, height: 720), frames: 30) {
            ExportFixture.noise($0, in: $1)
        }
        let document = try await ExportFixture.document(movie, in: directory)
        XCTAssertGreaterThan(document.fileSize, 1_000_000)
        var settings = VideoExportSettings()
        settings.sizeLimit = 1
        XCTAssertTrue(VideoEditorExporter(document: document).needsRender(settings))
        settings.sizeLimit = 50
        XCTAssertFalse(VideoEditorExporter(document: document).needsRender(settings))
    }

    func testEverySettingIsRemembered() throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "VideoExportSettingsTests")
        defer { ScratchDefaults.discard(name) }
        XCTAssertEqual(VideoExportSettings.load(defaults: defaults), VideoExportSettings(), "nothing stored: the defaults")
        var settings = VideoExportSettings()
        settings.format = .audio
        settings.mp4Resolution = .exact(width: 1080, height: 1920)
        settings.gifResolution = .exact(width: 300, height: 200)
        settings.quality = .low
        settings.frameRate = .fixed(24)
        settings.sizeLimit = 777
        settings.transparentBackground = true
        settings.gifFPS = 30
        settings.gifLoop = .threeTimes
        settings.save(defaults: defaults)
        XCTAssertEqual(VideoExportSettings.load(defaults: defaults), settings)
        settings.sizeLimit = nil
        settings.save(defaults: defaults)
        XCTAssertNil(VideoExportSettings.load(defaults: defaults).sizeLimit)

        // Values of another build or a damaged file: the default, never a trap.
        for (key, odd) in [(VideoExportSettings.formatKey, "av1"), (VideoExportSettings.frameRateKey, "61"),
                           (VideoExportSettings.gifLoopKey, "often"), (VideoExportSettings.qualityKey, "best"),
                           (VideoExportSettings.resolutionKey, "9000x10"), (VideoExportSettings.gifResolutionKey, "300x"),
                           (VideoExportSettings.sizeLimitKey, "-5"), (VideoExportSettings.gifFPSKey, "fast"),
                           (VideoExportSettings.transparentBackgroundKey, "perhaps")] {
            defaults.set(odd, forKey: key)
        }
        XCTAssertEqual(VideoExportSettings.load(defaults: defaults), VideoExportSettings())
        for size in [0, -1, 10_001, Int.max] {
            defaults.set(size, forKey: VideoExportSettings.sizeLimitKey)
            XCTAssertNil(VideoExportSettings.load(defaults: defaults).sizeLimit, "\(size)")
        }
        for value in ["1080x1920", "64x8192"] {
            XCTAssertEqual(VideoExportResolution(storedValue: value)?.storedValue, value)
        }
        for value in ["63x100", "100x8193", "1080x", "x1080", "1080x1920x3", "1080 x 1920", "-100x100"] {
            XCTAssertNil(VideoExportResolution(storedValue: value), value)
        }
        XCTAssertEqual(VideoExportResolution.custom(1081, 1921), .exact(width: 1080, height: 1920), "video has even sides")
    }

    func testIntentsRoundTripAndAnOldRatioMigratesToOriginal() throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "VideoExportSettingsTests")
        defer { ScratchDefaults.discard(name) }
        // An old ratio means nothing on another canvas: never shrink silently.
        defaults.set(0.5035, forKey: VideoExportSettings.legacyScaleKey)
        let migrated = VideoExportSettings.load(defaults: defaults)
        XCTAssertEqual(migrated.mp4Resolution, .original)
        XCTAssertEqual(migrated.gifResolution, .pointSize)

        var settings = migrated
        settings.mp4Resolution = .longEdge(1920)
        settings.gifResolution = .longEdge(640)
        settings.quality = .medium
        settings.gifFPS = 20
        settings.format = .gif
        settings.save(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: VideoExportSettings.legacyScaleKey))
        XCTAssertEqual(VideoExportSettings.load(defaults: defaults), settings)
        XCTAssertEqual(settings.resolution, .longEdge(640), "GIF uses its own size")
        settings.format = .mp4
        XCTAssertEqual(settings.resolution, .longEdge(1920))

        for value in ["", "1919", "-1", "Points", "original "] {
            XCTAssertNil(VideoExportResolution(storedValue: value), value)
        }
        for resolution in [VideoExportResolution.original, .pointSize] + VideoExportResolution.longEdges.map({ .longEdge($0) }) {
            XCTAssertEqual(VideoExportResolution(storedValue: resolution.storedValue), resolution)
        }
        defaults.set("not a size", forKey: VideoExportSettings.resolutionKey)
        XCTAssertEqual(VideoExportSettings.load(defaults: defaults).mp4Resolution, .original)
    }
}

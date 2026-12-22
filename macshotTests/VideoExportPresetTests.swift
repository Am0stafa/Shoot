import XCTest

/// Presets of the export panel: what they set, how the user's are kept.
@MainActor
final class VideoExportPresetTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUpWithError() throws { (defaults, suite) = try ScratchDefaults.make(prefix: "macshot-export-presets") }
    override func tearDown() { ScratchDefaults.discard(suite) }

    private func settings(_ format: VideoExportFormat, _ change: (inout VideoExportSettings) -> Void = { _ in }) -> VideoExportSettings {
        var settings = VideoExportSettings()
        settings.format = format
        change(&settings)
        return settings
    }
    private func preset(_ id: String) throws -> VideoExportPreset {
        try XCTUnwrap(VideoExportPresetStore.builtIns.first { $0.id == id })
    }

    // MARK: What they set

    func testBuiltInsDoWhatTheirNamesSay() throws {
        let everything = settings(.gif) {
            $0.quality = .low
            $0.frameRate = .fixed(24)
            $0.sizeLimit = 50
            $0.mp4Resolution = .exact(width: 200, height: 200)
            $0.gifFPS = 30
            $0.gifLoop = .once
        }
        func applied(_ id: String) throws -> VideoExportSettings { try preset(id).applied(to: everything) }
        for (id, edge) in [("youtube-1080p", 1920), ("youtube-4k", 3840)] {
            let youtube = try applied(id)
            XCTAssertEqual(youtube.format, .mp4)
            XCTAssertEqual(youtube.mp4Resolution, .longEdge(edge))
            XCTAssertEqual(youtube.quality, .high)
            XCTAssertEqual(youtube.frameRate, .source)
            XCTAssertNil(youtube.sizeLimit)
        }
        XCTAssertEqual(try applied("slack-email").sizeLimit, 25)
        XCTAssertEqual(try applied("github").sizeLimit, 10)
        XCTAssertEqual(try applied("github").resolution, .original)
        XCTAssertEqual(try applied("final-cut").format, .prores422)
        let gif = try applied("docs-gif")
        XCTAssertEqual(gif.format, .gif)
        XCTAssertEqual(gif.gifResolution, .pointSize)
        XCTAssertEqual(gif.gifLoop, .forever)
        XCTAssertEqual(VideoExportPresetStore.builtIns.filter(\.isVertical).map(\.id), ["social-vertical"])
        XCTAssertEqual(Set(VideoExportPresetStore.builtIns.map(\.id)).count, VideoExportPresetStore.builtIns.count)
    }

    /// Picking the GIF preset must not change the size movies are saved in.
    func testAPresetLeavesAloneWhatItsFormatHasNoUseFor() throws {
        let mine = settings(.mp4) {
            $0.mp4Resolution = .longEdge(1280)
            $0.quality = .medium
            $0.sizeLimit = 40
            $0.frameRate = .fixed(25)
            $0.transparentBackground = true
        }
        var gif = try preset("docs-gif").applied(to: mine)
        XCTAssertEqual(gif.format, .gif)
        gif.format = .mp4
        XCTAssertEqual(gif, mine)
        // A size limit decides the quality, so the picked one waits.
        XCTAssertEqual(try preset("github").applied(to: mine).quality, .medium)
        XCTAssertEqual(try preset("final-cut").applied(to: mine).sizeLimit, 40)
    }

    // MARK: Which one the panel shows

    func testTheSettingsNameTheirPreset() throws {
        func shown(_ settings: VideoExportSettings, picked: String? = nil) -> String? {
            VideoExportPresetStore.preset(for: settings, picked: picked, defaults: defaults)?.id
        }
        XCTAssertNil(shown(settings(.mp4)), "the default settings are no preset")
        for builtIn in VideoExportPresetStore.builtIns {
            XCTAssertEqual(shown(builtIn.applied(to: settings(.mp4)), picked: builtIn.id), builtIn.id)
        }
        var youtube = try preset("youtube-1080p").applied(to: settings(.mp4))
        XCTAssertEqual(shown(youtube), "youtube-1080p")
        youtube.gifFPS = 30
        XCTAssertEqual(shown(youtube), "youtube-1080p", "a movie has no use for GIF's frame rate")
        youtube.quality = .low
        XCTAssertNil(shown(youtube, picked: "youtube-1080p"))

        // 1080p at 30 fps on a wide video isn't meant for a phone.
        let vertical = try preset("social-vertical").applied(to: settings(.mp4))
        XCTAssertNil(shown(vertical))
        XCTAssertEqual(shown(vertical, picked: "social-vertical"), "social-vertical")

        // Two of the user's can say the same as each other or a built-in.
        let first = try XCTUnwrap(VideoExportPresetStore.save(settings(.hevc), named: "First", defaults: defaults))
        let second = try XCTUnwrap(VideoExportPresetStore.save(settings(.hevc), named: "Second", defaults: defaults))
        XCTAssertEqual(shown(settings(.hevc)), first.id)
        XCTAssertEqual(shown(settings(.hevc), picked: second.id), second.id)
        XCTAssertEqual(shown(settings(.hevc), picked: "gone"), first.id)
    }

    // MARK: The user's

    func testSavedPresetsComeBackAsTheyWere() throws {
        var saved: [VideoExportPreset] = []
        for (index, format) in VideoExportFormat.allCases.enumerated() {
            let settings = settings(format) {
                $0.resolution = [.original, .longEdge(1280), .exact(width: 1080, height: 1920)][index % 3]
                $0.quality = [.low, .medium, .high][index % 3]
                $0.frameRate = [.source, .fixed(24), .fixed(60)][index % 3]
                $0.sizeLimit = [nil, 25, 777][index % 3]
                $0.transparentBackground = index % 2 == 0
                $0.gifFPS = [10, 20, 30][index % 3]
                $0.gifLoop = GIFLoop.allCases[index % GIFLoop.allCases.count]
            }
            saved.append(try XCTUnwrap(VideoExportPresetStore.save(settings, named: "Mine \(index)", defaults: defaults)))
        }
        let loaded = VideoExportPresetStore.custom(defaults: defaults)
        XCTAssertEqual(loaded.map(\.id), saved.map(\.id))
        for (before, after) in zip(saved, loaded) {
            XCTAssertEqual(after.name, before.name)
            XCTAssertEqual(after.settings.format, before.settings.format)
            for current in [VideoExportSettings(), settings(.gif) { $0.sizeLimit = 5; $0.quality = .low }] {
                XCTAssertEqual(after.applied(to: current), before.applied(to: current), before.name)
            }
        }
    }

    /// Entries of another build, or damaged ones, cost themselves at most.
    func testOldNewAndDamagedEntriesDecode() throws {
        let stored = """
        [{"id": "new", "name": "Newer build", "format": "mp4", "resolution": "1920", "hdr": true, "sizeLimit": 25, "tags": ["a"]},
         {"name": "Older build", "format": "gif"},
         {"id": "x", "name": "No such format", "format": "av1"},
         {"id": "y", "format": "mp4"},
         "not a preset", 7, null,
         {"id": "odd", "name": "Odd values", "format": "hevc", "resolution": "12x9000", "quality": "best", "frameRate": "61",
          "sizeLimit": -4, "transparentBackground": "yes", "gifFPS": "fast", "gifLoop": "often"},
         {"id": "new", "name": "Same id", "format": "mp4"},
         {"id": "z", "name": "Newer build", "format": "gif"},
         {"id": "empty", "name": "", "format": "mp4"}]
        """
        defaults.set(Data(stored.utf8), forKey: VideoExportPresetStore.customPresetsKey)
        let presets = VideoExportPresetStore.custom(defaults: defaults)
        XCTAssertEqual(presets.map(\.name), ["Newer build", "Older build", "Odd values"])
        XCTAssertEqual(presets.map(\.id), ["new", "Older build", "odd"])
        XCTAssertEqual(presets[0].settings.mp4Resolution, .longEdge(1920))
        XCTAssertEqual(presets[0].settings.sizeLimit, 25)
        XCTAssertEqual(presets[1].applied(to: VideoExportSettings()), settings(.gif))
        XCTAssertEqual(presets[2].applied(to: VideoExportSettings()), settings(.hevc))
        for damaged in ["", "{", "{\"id\": 1}", "[1, 2]"] {
            defaults.set(Data(damaged.utf8), forKey: VideoExportPresetStore.customPresetsKey)
            XCTAssertEqual(VideoExportPresetStore.custom(defaults: defaults), [])
        }
        defaults.set("text", forKey: VideoExportPresetStore.customPresetsKey)
        XCTAssertEqual(VideoExportPresetStore.custom(defaults: defaults), [])
    }

    func testNames() throws {
        func problem(_ name: String, _ id: String? = nil) -> VideoExportPresetStore.NameProblem? {
            VideoExportPresetStore.problem(withName: name, for: id, defaults: defaults)
        }
        for empty in ["", "  ", "\n"] { XCTAssertEqual(problem(empty), .empty) }
        XCTAssertEqual(problem("youtube 4k "), .builtIn)
        XCTAssertNil(problem("Team channel"))
        let team = try XCTUnwrap(VideoExportPresetStore.save(settings(.mp4), named: "  Team\nchannel ", defaults: defaults))
        XCTAssertEqual(team.name, "Team channel")
        XCTAssertEqual(problem("team CHANNEL"), .taken)
        XCTAssertNil(problem("team CHANNEL", team.id), "its own name in capitals")
        let long = try XCTUnwrap(VideoExportPresetStore.save(settings(.mp4), named: String(repeating: "é", count: 200), defaults: defaults))
        XCTAssertEqual(long.name.count, VideoExportPreset.nameLimit)
        XCTAssertNil(VideoExportPresetStore.save(settings(.mp4), named: "GitHub (under 10 MB)", defaults: defaults))
        XCTAssertEqual(VideoExportPresetStore.custom(defaults: defaults).count, 2)
    }

    func testSavingRenamingAndDeleting() throws {
        let store = VideoExportPresetStore.self
        let a = try XCTUnwrap(store.save(settings(.mp4), named: "A", defaults: defaults))
        let b = try XCTUnwrap(store.save(settings(.gif), named: "B", defaults: defaults))
        // The same name again is that preset with other settings.
        let replaced = try XCTUnwrap(store.save(settings(.hevc), named: "a", defaults: defaults))
        XCTAssertEqual(replaced.id, a.id)
        XCTAssertEqual(store.custom(defaults: defaults).map(\.name), ["a", "B"])
        XCTAssertEqual(store.custom(defaults: defaults).first?.settings.format, .hevc)

        XCTAssertFalse(store.rename(id: b.id, to: "A", defaults: defaults), "taken")
        XCTAssertFalse(store.rename(id: b.id, to: " ", defaults: defaults))
        XCTAssertFalse(store.rename(id: "gone", to: "C", defaults: defaults))
        XCTAssertTrue(store.rename(id: b.id, to: "C", defaults: defaults))
        XCTAssertEqual(store.custom(defaults: defaults).map(\.name), ["a", "C"])

        store.delete(id: a.id, defaults: defaults)
        store.delete(id: "gone", defaults: defaults)
        XCTAssertEqual(store.custom(defaults: defaults).map(\.id), [b.id])
    }

    /// They are settings like the others: Export Settings takes them along.
    func testSavedPresetsAreExportedWithTheSettings() {
        XCTAssertTrue(SettingsPortability.isPortable(VideoExportPresetStore.customPresetsKey))
        for key in ["videoExportFrameRate", "videoExportSizeLimit", "videoExportTransparentBackground", "gifExportLoop"] {
            XCTAssertTrue(SettingsPortability.isPortable(key), key)
        }
    }
}

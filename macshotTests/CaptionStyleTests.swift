import CoreImage
import XCTest

/// How captions look: exactly as always until a style is picked, then as the
/// style says, with the word that is being said marked.
@MainActor
final class CaptionStyleTests: XCTestCase {

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private let context = CIContext(options: [.workingColorSpace: CaptionStyleTests.space])
    private let wide = CGSize(width: 1920, height: 1080), upright = CGSize(width: 1080, height: 1920)

    // MARK: Frames

    /// A picture's pixels, from the top left.
    private struct Pixels: Equatable {
        let width: Int, height: Int
        let bytes: [UInt8]

        /// Columns and rows of the pixels that are `wanted`, given red, green and blue.
        func area(_ wanted: (Int, Int, Int) -> Bool) -> (columns: ClosedRange<Int>, rows: ClosedRange<Int>, count: Int)? {
            var columns: ClosedRange<Int>?, rows: ClosedRange<Int>?, count = 0
            for row in 0..<height {
                for column in 0..<width {
                    let index = (row * width + column) * 4
                    guard wanted(Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2])) else { continue }
                    count += 1
                    columns = min(columns?.lowerBound ?? column, column)...max(columns?.upperBound ?? column, column)
                    rows = min(rows?.lowerBound ?? row, row)...max(rows?.upperBound ?? row, row)
                }
            }
            guard let columns, let rows else { return nil }
            return (columns, rows, count)
        }
    }

    private func pixels(_ image: CIImage, _ size: CGSize) -> Pixels {
        let width = Int(size.width), height = Int(size.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        context.render(image, toBitmap: &bytes, rowBytes: width * 4, bounds: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: Self.space)
        return Pixels(width: width, height: height, bytes: bytes)
    }

    private func gray(_ size: CGSize) -> CIImage {
        CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(origin: .zero, size: size))
    }

    /// The frame of a gray recording at `time`, as the editor and every export
    /// render it.
    private func frame(_ captions: [VideoCaptionSegment], _ style: VideoCaptionStyle, at time: Double, size: CGSize, scale: CGFloat = 1) throws -> Pixels {
        var look = VideoFrameStyle()
        look.enabled = false
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: size, crop: CGRect(x: 0, y: 0, width: 1, height: 1), frame: look, scale: scale))
        let scene = VideoSceneSnapshot(layout: layout, background: nil, foreground: nil, camera: .empty, cameraMotionBlur: 0, cursor: nil,
                                       keystrokes: [], keystrokeStyle: VideoKeystrokeStyle(), captions: captions, captionStyle: style, webcam: nil)
        return pixels(VideoSceneRenderer.render(content: gray(size), time: time, scene: scene, censors: [], texts: []), layout.canvasSize)
    }

    private func isGray(_ r: Int, _ g: Int, _ b: Int) -> Bool { abs(r - 128) < 3 && abs(g - 128) < 3 && abs(b - 128) < 3 }

    private func timed(_ text: String, _ times: [(Double, Double)], end: Double? = nil) -> VideoCaptionSegment {
        let words = zip(CaptionWords.ranges(in: text), times).map { VideoCaptionWord(range: $0, start: $1.0, end: $1.1) }
        return VideoCaptionSegment(startTime: times[0].0, endTime: end ?? times[times.count - 1].1, text: text, words: words)
    }

    // MARK: Older projects

    /// Composed by hand with what the drawing code used before there were styles.
    func testCaptionsOfOlderProjectsLookTheSame() throws {
        let texts = ["How it looked before", "A caption that is so long that it goes over two lines, which nobody would call short",
                     "Donaudampfschifffahrtselektrizitätenhauptbetriebswerkbauunterbeamtengesellschaft"]
        for (index, text) in texts.enumerated() {
            for (background, position, size) in [(true, "bottomCenter", wide), (false, "topLeft", wide), (true, "center", upright), (false, "bottomRight", upright)] {
                let fontSize: CGFloat = [44, 60, 71.5][index]
                let json = """
                    {"version":1,"sourceDuration":10,"trimStart":0,"trimEnd":10,
                     "look":{"captions":{"show":true,"fontSize":\(fontSize),"position":"\(position)","background":\(background),"maxWords":7}},
                     "captions":[{"id":"\(UUID().uuidString)","startTime":1,"endTime":4,"text":"\(text)"}]}
                    """
                let project = try XCTUnwrap(VideoProject.decode(Data(json.utf8)))
                XCTAssertTrue(project.look.captions.isPlain)
                let label = try XCTUnwrap(OverlayTextCache.render(
                    text: text, fontSize: fontSize, weight: .semibold, color: CGColor(gray: 1, alpha: 1), background: background ? CGColor(gray: 0, alpha: 0.62) : nil,
                    padding: CGSize(width: fontSize * 0.55, height: fontSize * 0.3), radius: fontSize * 0.35, maxWidth: size.width * 0.82, border: false, shadow: !background))
                let anchor = try XCTUnwrap(VideoOverlayPosition(rawValue: position)).anchor
                let x = 54 + (size.width - label.extent.width - 108) * anchor.x, top = 54 + (size.height - label.extent.height - 108) * anchor.y
                let placed = label.transformed(by: CGAffineTransform(translationX: x, y: size.height - top - label.extent.height))
                XCTAssertEqual(try frame(project.captions, project.look.captions, at: 2.5, size: size), pixels(placed.composited(over: gray(size)), size), text)
                let half = VideoSceneRenderer.withOpacity(placed, 0.5).composited(over: gray(size))
                let fading = try frame(project.captions, project.look.captions, at: 1.06, size: size)
                XCTAssertTrue(zip(fading.bytes, pixels(half, size).bytes).allSatisfy { abs(Int($0) - Int($1)) <= 1 }, "\(text) fades in as before")
                XCTAssertNil(try frame(project.captions, project.look.captions, at: 4, size: size).area { !isGray($0, $1, $2) })
            }
        }
    }

    func testAnOlderStyleIsPlainAndANewOneSurvivesTheFile() throws {
        let old = try JSONDecoder().decode(VideoCaptionStyle.self, from: Data(#"{"show":false,"fontSize":80,"position":"topRight","background":false,"maxWords":3}"#.utf8))
        XCTAssertTrue(old.isPlain)
        XCTAssertEqual([old.fontSize, Double(old.maxWords)], [80, 3])
        XCTAssertEqual(old.position, .topRight)

        for preset in VideoCaptionPreset.allCases {
            XCTAssertEqual(try JSONDecoder().decode(VideoCaptionStyle.self, from: JSONEncoder().encode(preset.style)), preset.style)
        }
        XCTAssertTrue(VideoCaptionPreset.clean.style.isPlain)
        XCTAssertEqual(VideoCaptionPreset.allCases.filter(\.style.isPlain), [.clean])

        let damaged = try JSONDecoder().decode(VideoCaptionStyle.self, from: Data(#"""
            {"fontFamily":7,"weight":"ultra","color":"red","boxColor":{"r":9,"a":-1},"outline":40,"offset":-3,"maxLines":-2,"letterCase":3,"highlight":"glow","fontSize":1e9}
            """#.utf8))
        XCTAssertEqual(damaged.fontFamily, VideoCaptionStyle.systemFont)
        XCTAssertEqual(damaged.weight, .semibold)
        XCTAssertEqual(damaged.color, .white)
        XCTAssertEqual(damaged.boxColor, VideoRGBA(1, 0, 0, 0))
        XCTAssertEqual([damaged.outline, damaged.offset, damaged.fontSize], [0.2, -0.5, 120])
        XCTAssertEqual(damaged.maxLines, 0)
        XCTAssertEqual(damaged.letterCase, .asTyped)
        XCTAssertEqual(damaged.highlight, .none)
    }

    func testReadyMadeStyles() {
        var current = VideoCaptionStyle()
        current.show = false
        current.fontSize = 99
        for preset in VideoCaptionPreset.allCases {
            let style = preset.applied(to: current)
            XCTAssertFalse(style.show, "picking a style doesn't bring captions back that were turned off")
            XCTAssertEqual(VideoCaptionPreset.of(style), preset)
            current = style
            current.fontSize += 1
            XCTAssertNil(VideoCaptionPreset.of(current), "changed by hand")
        }
    }

    func testAReadyMadeStyleLeavesCaptionsWhereTheyWerePut() {
        var current = VideoCaptionPreset.boldSocial.style
        XCTAssertEqual(VideoCaptionPreset.clean.applied(to: current).offset, 0, "only the last style put them there")
        (current.position, current.offset) = (.topCenter, 0)
        for preset in VideoCaptionPreset.allCases {
            let style = preset.applied(to: current)
            XCTAssertEqual(style.position, .topCenter)
            XCTAssertEqual(VideoCaptionPreset.of(style), preset)
        }
        (current.position, current.offset) = (.bottomCenter, -0.3)
        XCTAssertEqual(VideoCaptionPreset.karaoke.applied(to: current).offset, -0.3)
    }

    // MARK: The word being said

    func testTheSpokenWordTakesItsColor() throws {
        var style = VideoCaptionStyle()
        style.highlight = .color
        style.highlightColor = VideoRGBA(0, 1, 0)
        let caption = timed("One two three", [(1, 1.6), (1.6, 2.4), (3.2, 4)], end: 4.5)
        func lit(_ time: Double) throws -> ClosedRange<Int>? {
            try frame([caption], style, at: time, size: wide).area { $1 > 200 && $0 < 90 && $2 < 90 }?.columns
        }
        let one = try XCTUnwrap(try lit(1.3)), two = try XCTUnwrap(try lit(2)), three = try XCTUnwrap(try lit(3.5))
        XCTAssertLessThan(one.upperBound, two.lowerBound)
        XCTAssertLessThan(two.upperBound, three.lowerBound)
        XCTAssertEqual(try lit(1.5999), one, "to the last moment")
        XCTAssertEqual(try lit(1.6), two, "from the first")
        XCTAssertEqual(try lit(2.6), two, "just after it")
        XCTAssertNil(try lit(3), "nobody speaks")
        XCTAssertEqual(try lit(3.2), three)
        // The other words are white, and nothing moves when the light does.
        let white = try [1.3, 3.0, 3.5].map { try XCTUnwrap(try frame([caption], style, at: $0, size: wide).area { $0 > 240 && $1 > 240 && $2 > 240 }) }
        XCTAssertGreaterThan(white[0].columns.lowerBound, one.upperBound)
        XCTAssertLessThan(white[2].columns.upperBound, three.lowerBound)
        XCTAssertEqual(Double(white[1].columns.lowerBound), Double(one.lowerBound), accuracy: 3)
        XCTAssertEqual(Double(white[1].columns.upperBound), Double(three.upperBound), accuracy: 3)
    }

    /// An imported caption has no word times: its words take turns.
    func testWordsWithoutTimesTakeTurns() throws {
        var style = VideoCaptionStyle()
        style.highlight = .color
        style.highlightColor = VideoRGBA(0, 1, 0)
        let caption = VideoCaptionSegment(startTime: 2, endTime: 8, text: "One two three")
        let places = try stride(from: 2.5, to: 8, by: 1).map { time in
            try XCTUnwrap(try frame([caption], style, at: time, size: wide).area { $1 > 200 && $0 < 90 && $2 < 90 }).columns.lowerBound
        }
        XCTAssertEqual(places[0], places[1])
        XCTAssertEqual(places[2], places[3])
        XCTAssertEqual(places[4], places[5])
        XCTAssertTrue(places[1] < places[2] && places[3] < places[4])
    }

    func testAPillLiesUnderTheSpokenWord() throws {
        var style = VideoCaptionStyle()
        style.highlight = .pill
        style.highlightColor = VideoRGBA(1, 0, 0)
        let caption = timed("One two three", [(1, 2), (2, 3), (3, 4)])
        func pill(_ time: Double) throws -> (columns: ClosedRange<Int>, rows: ClosedRange<Int>, count: Int) {
            try XCTUnwrap(try frame([caption], style, at: time, size: wide).area { $0 > 220 && $1 < 60 && $2 < 60 })
        }
        let one = try pill(1.5), two = try pill(2.5), three = try pill(3.5)
        XCTAssertLessThan(one.columns.lowerBound, two.columns.lowerBound)
        XCTAssertLessThan(two.columns.upperBound, three.columns.upperBound)
        XCTAssertEqual(one.rows, three.rows)
        for shape in [one, two, three] {
            XCTAssertGreaterThan(shape.count, shape.columns.count * shape.rows.count / 2, "filled, not only its letters")
            XCTAssertGreaterThan(shape.rows.count, 44)
        }
        // Dark letters on a light pill, light ones on a dark pill.
        style.highlightColor = VideoRGBA(1, 1, 0)
        let light = try frame([caption], style, at: 1.5, size: wide)
        XCTAssertNotNil(light.area { $0 < 40 && $1 < 40 && $2 < 40 })
    }

    /// A whole caption in a style takes the place of the old drawing: same text,
    /// same size, same place.
    func testAStyleChangesOnlyWhatItSays() throws {
        let caption = VideoCaptionSegment(startTime: 1, endTime: 4, text: "How it looks")
        var style = VideoCaptionStyle()
        let before = try XCTUnwrap(try frame([caption], style, at: 2.5, size: wide).area { !isGray($0, $1, $2) })
        style.color = VideoRGBA(0, 1, 1)
        let after = try frame([caption], style, at: 2.5, size: wide)
        let box = try XCTUnwrap(after.area { !isGray($0, $1, $2) })
        XCTAssertEqual(Double(box.columns.lowerBound), Double(before.columns.lowerBound), accuracy: 2)
        XCTAssertEqual(Double(box.columns.upperBound), Double(before.columns.upperBound), accuracy: 2)
        XCTAssertEqual(Double(box.rows.lowerBound), Double(before.rows.lowerBound), accuracy: 2)
        XCTAssertEqual(Double(box.rows.upperBound), Double(before.rows.upperBound), accuracy: 2)
        XCTAssertNotNil(after.area { $0 < 60 && $1 > 220 && $2 > 220 })
        style.outline = 0.1
        style.outlineColor = VideoRGBA(1, 0, 0)
        XCTAssertNotNil(try frame([caption], style, at: 2.5, size: wide).area { $0 > 220 && $1 < 60 && $2 < 60 })
        style.offset = -0.3
        let raised = try XCTUnwrap(try frame([caption], style, at: 2.5, size: wide).area { !isGray($0, $1, $2) })
        XCTAssertEqual(Double(raised.rows.lowerBound), Double(box.rows.lowerBound) - 0.3 * 1080, accuracy: 2)
    }

    // MARK: Inside the picture

    private let hardTexts = [
        "This is one of those sentences that go on and on and on because whoever says it never finds a place to stop and take a breath, not even here.",
        "Donaudampfschifffahrtselektrizitätenhauptbetriebswerkbauunterbeamtengesellschaft ist ein Wort",
        "今日はとてもいい天気なので、みんなで公園に行ってお弁当を食べながらゆっくり話をしようと思っています。",
        "هذه جملة طويلة جدا لا يتوقف قائلها عن الكلام حتى يصل إلى نهاية الشاشة ثم يعود من البداية مرة أخرى",
        "👩‍👩‍👧‍👦 Emoji 🎉🎉🎉 everywhere 🚀", "Short", String(repeating: "word ", count: 400),
    ]

    func testNothingLeavesTheCanvas() throws {
        var styles = VideoCaptionPreset.allCases.map(\.style)
        styles[0].color = VideoRGBA(1, 1, 0)
        for highlight in VideoCaptionHighlight.allCases {
            var huge = VideoCaptionStyle()
            huge.fontSize = 120; huge.weight = .heavy; huge.letterCase = .upper; huge.outline = 0.2; huge.highlight = highlight
            styles.append(huge)
        }
        for canvas in [wide, upright, CGSize(width: 1080, height: 1080), CGSize(width: 270, height: 480), CGSize(width: 3840, height: 1080)] {
            let whole = CGRect(origin: .zero, size: canvas)
            for text in hardTexts {
                let caption = VideoCaptionSegment(startTime: 0, endTime: 10, text: text)
                for var style in styles {
                    for time in [0.5, 9.5] {
                        let picture = try XCTUnwrap(CaptionArtwork.picture(of: caption, at: CaptionMoment(source: time), style: style, canvas: canvas))
                        for position in VideoOverlayPosition.allCases {
                            for offset in [-0.5, 0, 0.5] {
                                (style.position, style.offset) = (position, offset)
                                let place = CGRect(origin: CaptionArtwork.origin(for: picture.frame.size, style: style, canvas: canvas), size: picture.frame.size)
                                XCTAssertTrue(whole.contains(place), "\(place) in \(canvas), \(position) \(offset): \(text.prefix(20))")
                                XCTAssertEqual(place.origin, CGPoint(x: place.minX.rounded(), y: place.minY.rounded()), "sharp edges")
                            }
                        }
                    }
                }
            }
        }
    }

    /// The same words end each line in the small preview and in every file.
    func testLinesBreakAlikeAtEverySize() throws {
        for preset in VideoCaptionPreset.allCases {
            for text in hardTexts.dropLast() {
                let caption = VideoCaptionSegment(startTime: 0, endTime: 10, text: text)
                func lines(_ width: CGFloat, _ height: CGFloat) throws -> [NSRange] {
                    try XCTUnwrap(CaptionArtwork.layout(of: caption, words: [], style: preset.style, canvas: CGSize(width: width, height: height))).layout.lines.map(\.range)
                }
                XCTAssertEqual(try lines(853, 480), try lines(1920, 1080), "\(preset) \(text.prefix(20))")
                XCTAssertEqual(try lines(3840, 2160), try lines(1920, 1080))
                XCTAssertEqual(try lines(303, 540), try lines(1080, 1920))
            }
        }
    }

    func testAWordIsNeverBrokenAsLongAsItCanBeRead() throws {
        var style = VideoCaptionStyle()
        style.fontSize = 120
        style.weight = .bold
        let caption = VideoCaptionSegment(startTime: 0, endTime: 10, text: "An unbelievably straightforward explanation")
        let layout = try XCTUnwrap(CaptionArtwork.layout(of: caption, words: [], style: style, canvas: upright)).layout
        XCTAssertLessThan(layout.fontSize, 120)
        XCTAssertGreaterThan(layout.fontSize, 60)
        let text = layout.text as NSString
        for line in layout.lines.dropLast() { XCTAssertEqual(text.substring(with: NSRange(location: NSMaxRange(line.range) - 1, length: 1)), " ") }
        XCTAssertFalse(CaptionArtwork.fits(caption, style: style, canvas: upright))
        XCTAssertTrue(CaptionArtwork.fits(caption, style: style, canvas: wide))
    }

    func testLinesAreOfSimilarLength() throws {
        let caption = VideoCaptionSegment(startTime: 0, endTime: 10, text: "This caption is only a few words too long for one line of it")
        var style = VideoCaptionStyle()
        style.fontSize = 72
        let layout = try XCTUnwrap(CaptionArtwork.layout(of: caption, words: [], style: style, canvas: wide)).layout
        XCTAssertEqual(layout.lines.count, 2)
        XCTAssertGreaterThan(layout.lines[1].width, layout.lines[0].width * 0.7)
    }

    /// Two lines at a time: the caption goes on when the next words are said.
    func testPagesFollowTheSpeaker() throws {
        var style = VideoCaptionStyle()
        style.fontSize = 80
        style.maxLines = 2
        let text = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen"
        let caption = timed(text, (0..<16).map { (Double($0), Double($0) + 0.9) })
        let layout = try XCTUnwrap(CaptionArtwork.layout(of: caption, words: caption.words, style: style, canvas: upright)).layout
        XCTAssertGreaterThan(layout.pages.count, 1)
        XCTAssertTrue(layout.pages.allSatisfy { $0.count <= 2 })
        XCTAssertGreaterThan(layout.pages[layout.pages.count - 1].count + layout.pages.count, 2)
        var shown = 0
        for word in 0..<16 {
            let page = layout.page(ofWord: word)
            XCTAssertTrue(page == shown || page == shown + 1)
            shown = page
            let lines = layout.lines[layout.pages[page]].map(\.range)
            XCTAssertTrue(lines.contains { NSIntersectionRange($0, caption.words[word].range).length > 0 }, "word \(word) is on screen when it is said")
        }
        XCTAssertEqual(shown, layout.pages.count - 1)
        // The picture at a word's first moment is the one of its page.
        let turn = try XCTUnwrap((1..<16).first { layout.page(ofWord: $0) == 1 })
        func picture(_ time: Double) throws -> CIImage { try XCTUnwrap(CaptionArtwork.picture(of: caption, at: CaptionMoment(source: time), style: style, canvas: upright)).image }
        XCTAssertTrue(try picture(Double(turn) - 0.01) === (try picture(0)))
        XCTAssertFalse(try picture(Double(turn)) === (try picture(0)))
        XCTAssertTrue(try picture(Double(turn)) === (try picture(Double(turn) + 0.5)), "drawn once")
    }

    // MARK: Fonts and letters

    func testAFontThatIsNotInstalledFallsBack() throws {
        let caption = VideoCaptionSegment(startTime: 1, endTime: 4, text: "Which font is this?")
        var style = VideoCaptionPreset.minimal.style
        let system = try frame([caption], style, at: 2.5, size: wide, scale: 0.5)
        style.fontFamily = "No Such Font 5f1c"
        XCTAssertEqual(try frame([caption], style, at: 2.5, size: wide, scale: 0.5), system)
        XCTAssertFalse(CaptionFont.isInstalled(style.fontFamily))
        style.fontFamily = "Courier"
        XCTAssertTrue(CaptionFont.isInstalled("Courier"))
        XCTAssertNotEqual(try frame([caption], style, at: 2.5, size: wide, scale: 0.5), system)
        var bold = style
        bold.weight = .heavy
        XCTAssertNotEqual(try frame([caption], bold, at: 2.5, size: wide, scale: 0.5), try frame([caption], style, at: 2.5, size: wide, scale: 0.5))
    }

    func testCapitalsKeepTheirWords() {
        let text = "Die Straße: groß & ﬁn"
        let words = CaptionWords.ranges(in: text)
        for letterCase in VideoCaptionCase.allCases {
            let shown = letterCase.apply(to: text, words: words)
            XCTAssertEqual(shown.words.map { (shown.text as NSString).substring(with: $0) },
                           letterCase == .upper ? ["DIE", "STRASSE:", "GROSS", "FIN"] : letterCase == .lower ? ["die", "straße:", "groß", "ﬁn"] : ["Die", "Straße:", "groß", "ﬁn"])
        }
        XCTAssertEqual(VideoCaptionCase.upper.apply(to: "", words: []).text, "")
        XCTAssertEqual(VideoCaptionCase.upper.apply(to: "ab", words: [NSRange(location: 1, length: 9), NSRange(location: 7, length: 1)]).words.count, 2)
    }

    // MARK: From one caption to the next

    func testCaptionsThatFollowEachOtherDoNotBlink() {
        let captions = [VideoCaptionSegment(startTime: 1, endTime: 2, text: "a"), VideoCaptionSegment(startTime: 2, endTime: 3, text: "b"),
                        VideoCaptionSegment(startTime: 5, endTime: 6, text: "c")]
        func opacity(_ time: Double, _ captions: [VideoCaptionSegment]) -> Double {
            Double(CaptionClock.recording.active(at: time, source: time, in: captions)?.opacity ?? 0)
        }
        XCTAssertEqual(opacity(1.06, captions), 0.5, accuracy: 0.01, "appears")
        XCTAssertEqual(opacity(1.99, captions), 1)
        XCTAssertEqual(opacity(2, captions), 1)
        XCTAssertEqual(opacity(2.94, captions), 0.5, accuracy: 0.01, "goes")
        XCTAssertEqual(opacity(5.06, captions), 0.5, accuracy: 0.01)
        // As older projects always had it.
        let old = captions.map { caption -> VideoCaptionSegment in
            var caption = caption
            caption.startHeld = nil
            return caption
        }
        XCTAssertEqual(opacity(1.99, old), 0.083, accuracy: 0.01)
        XCTAssertEqual(opacity(2.06, old), 0.5, accuracy: 0.01)
    }
}

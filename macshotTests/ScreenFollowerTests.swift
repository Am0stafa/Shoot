import VideoToolbox
import XCTest

/// Draws frames of a screen recording and takes their brightness, the way a
/// decoded movie gives it.
nonisolated final class PlaneFixture {
    let size: CGSize
    private let picture: CVPixelBuffer, stored: CVPixelBuffer, context: CGContext
    private let transfer: VTPixelTransferSession
    /// Up to this much brighter or darker, another way in every frame.
    var noise = 0
    private var seed: UInt64 = 88_172_645_463_325_252

    init(_ size: CGSize) throws {
        self.size = size
        func buffer(_ format: OSType) throws -> CVPixelBuffer {
            var result: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height), format, [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &result)
            let pixels = try XCTUnwrap(result)
            CVBufferSetAttachment(pixels, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            return pixels
        }
        picture = try buffer(kCVPixelFormatType_32BGRA)
        stored = try buffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        CVPixelBufferLockBaseAddress(picture, [])
        context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(picture), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                          bytesPerRow: CVPixelBufferGetBytesPerRow(picture), space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        CVPixelBufferUnlockBaseAddress(picture, [])
        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        transfer = try XCTUnwrap(session)
    }

    func plane(_ draw: (CGContext) -> Void) throws -> LumaPlane {
        CVPixelBufferLockBaseAddress(picture, [])
        context.saveGState()
        draw(context)
        context.restoreGState()
        CVPixelBufferUnlockBaseAddress(picture, [])
        XCTAssertEqual(VTPixelTransferSessionTransferImage(transfer, from: picture, to: stored), noErr)
        let plane = try XCTUnwrap(LumaPlane(stored))
        if noise > 0 {
            // Every eighth pixel is enough of a disturbance, and quick to do.
            for index in stride(from: Int(seed % 8), to: plane.width * plane.height, by: 8) {
                seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                plane.bytes[index] = UInt8(clamping: Int(plane.bytes[index]) + Int(seed % UInt64(2 * noise + 1)) - noise)
            }
        }
        return plane
    }
}

/// Finding a piece of the screen again in the next frame, to the pixel.
final class ScreenFollowerTests: XCTestCase {
    private typealias View = SecretPage.View
    private static let size = CGSize(width: 1280, height: 800)
    private static let window = CGRect(x: 100, y: 40, width: 900, height: 700)

    private struct Result {
        var steps: [ScreenFollower.Step] = []
        var missed: [Int] = [], short: [Int] = [], wrong: [Int] = []
        var worst: CGFloat = 0
        var milliseconds = 0.0
    }

    /// Follows the secret from the first of `views` through all the others.
    /// - Parameter over: Drawn on top of a frame, over whatever is there.
    private func follow(_ page: SecretPage, _ views: [View], noise: Int = 0, padding: CGFloat = 4,
                        over: ((CGContext, Int) -> Void)? = nil) throws -> Result {
        let fixture = try PlaneFixture(Self.size)
        fixture.noise = noise
        func plane(_ index: Int) throws -> LumaPlane {
            try fixture.plane { context in
                page.draw(views[index], showing: true, in: context)
                over?(context, index)
            }
        }
        let start = page.place(views[0]).insetBy(dx: -padding, dy: -padding)
        let follower = try XCTUnwrap(ScreenFollower(start, in: plane(0)))
        var result = Result(), time = 0.0, hiddenInSight = 0
        for index in views.indices.dropFirst() {
            let frame = try plane(index), begin = ProcessInfo.processInfo.systemUptime
            let step = follower.step(in: frame)
            time += ProcessInfo.processInfo.systemUptime - begin
            result.steps.append(step)
            let truth = page.place(views[index]), visible = page.visible(views[index], in: Self.size)
            guard case .here(let rect) = step else {
                // The last pixels of a line have hardly anything in them. It counts
                // as hidden then, and whoever covers it waits a moment.
                if case .hidden(let rect) = step {
                    if let visible {
                        hiddenInSight += 1
                        if hiddenInSight > 12 || visible.height > 7 { result.missed.append(index) }
                        if !rect.contains(visible) { result.short.append(index) }
                    } else if abs(rect.minY - truth.minY + padding) > 1.5 { result.wrong.append(index) }
                } else if let visible, visible.height > 3, visible.width > 6 {
                    result.missed.append(index)
                }
                continue
            }
            if let visible {
                if !rect.contains(visible) { result.short.append(index) }
                result.worst = max(result.worst, abs(rect.midX - truth.midX), abs(rect.midY - truth.midY))
            } else if abs(rect.midY - truth.midY) > 40 {
                result.wrong.append(index)
            }
        }
        result.milliseconds = time * 1000 / Double(max(1, views.count - 1))
        return result
    }

    private func assertFollowed(_ name: String, _ result: Result, worst: CGFloat = 0.5, line: UInt = #line) {
        XCTAssertEqual(result.missed, [], "\(name): lost although it is in sight", line: line)
        XCTAssertEqual(result.short, [], "\(name): not all of it", line: line)
        XCTAssertEqual(result.wrong, [], "\(name): somewhere else", line: line)
        XCTAssertLessThanOrEqual(result.worst, worst, "\(name): next to it", line: line)
        print("FOLLOWED \(name): \(result.steps.count) frames, off by \(result.worst) px at most, \(String(format: "%.1f", result.milliseconds)) ms a frame")
    }

    func testAPageThatScrollsByAnyDistance() throws {
        let page = SecretPage(width: 900, secretLine: 30)
        for speed in [1, 3, 12, 40, 97, 333] as [CGFloat] {
            // From below the window's lower edge until it has gone under the title bar.
            let start = page.secret.minY - 640
            let views = (0...Int(700 / speed)).map { View(window: Self.window, scroll: start + CGFloat($0) * speed) }
            assertFollowed("scrolling by \(speed)", try follow(page, views))
        }
    }

    func testAPageThatJumpsBackAndForth() throws {
        let page = SecretPage(width: 900, secretLine: 30), top = page.secret.minY
        let views = [400, 100, 500, 20, 21, 600, 300, 310, 305].map { View(window: Self.window, scroll: top - $0) }
        assertFollowed("jumping", try follow(page, views))
    }

    func testAWindowThatMoves() throws {
        let page = SecretPage(width: 600, secretLine: 8)
        for (dx, dy) in [(9, 5), (30, 18), (-14, 3), (0, -21), (70, -40)] as [(CGFloat, CGFloat)] {
            let views = (0..<12).map { View(window: CGRect(x: 300 + dx * CGFloat($0), y: 280 + dy * CGFloat($0), width: 560, height: 400), scroll: 30) }
            assertFollowed("window by \(dx), \(dy)", try follow(page, views))
        }
    }

    func testAWindowThatMovesWhileItsPageScrolls() throws {
        let page = SecretPage(width: 600, secretLine: 12)
        let views = (0..<20).map { View(window: CGRect(x: 300 + 11 * CGFloat($0), y: 200 - 7 * CGFloat($0), width: 560, height: 460), scroll: 13 * CGFloat($0)) }
        assertFollowed("both", try follow(page, views))
    }

    /// The rows of a list differ in a letter or two.
    func testRowsThatReadAlmostTheSame() throws {
        for dark in [false, true] {
            let page = SecretPage(width: 900, lines: 90, secretLine: 40, secret: "user0.name@company4.test", similar: true, dark: dark)
            // By a few pixels, by one row, two, five and ten, and by a bit more than one.
            for speed in [4, 26, 52, 130, 260, 31] as [CGFloat] {
                let start = page.secret.minY - 600
                let views = (0...Int(min(30, 640 / speed))).map { View(window: Self.window, scroll: start + CGFloat($0) * speed) }
                assertFollowed("list by \(speed)\(dark ? ", dark" : "")", try follow(page, views))
            }
        }
    }

    /// Two rows with the same text. After a step of one row the other one is where
    /// this one was.
    func testRowsThatReadTheSame() throws {
        for copies in [[31], [29], [29, 31], [28, 29, 31, 32]] as [Set<Int>] {
            let page = SecretPage(width: 900, lines: 90, secretLine: 30, copies: copies), start = page.secret.minY - 300
            for speed in [26, -26, 52, -52, 7] as [CGFloat] {
                let views = (0...8).map { View(window: Self.window, scroll: start + CGFloat($0) * speed) }
                assertFollowed("rows \(copies.sorted()) by \(speed)", try follow(page, views))
            }
        }
    }

    /// What a codec leaves of a still picture isn't still.
    func testNoiseMovesNothing() throws {
        let page = SecretPage(width: 900, secretLine: 30, dark: true), start = page.secret.minY - 500
        assertFollowed("still, noisy", try follow(page, (0..<12).map { _ in View(window: Self.window, scroll: start) }, noise: 6))
        assertFollowed("scrolling, noisy", try follow(page, (0..<30).map { View(window: Self.window, scroll: start + 14 * CGFloat($0)) }, noise: 6))
    }

    /// A page can stop between two pixels. The letters are blurred a little
    /// differently then.
    func testAPageBetweenTwoPixels() throws {
        let page = SecretPage(width: 900, secretLine: 30), start = page.secret.minY - 600
        let views = (0..<60).map { View(window: Self.window, scroll: start + (6.5 * CGFloat($0))) }
        assertFollowed("half pixels", try follow(page, views), worst: 1.5)
    }

    /// The pointer over it, its row highlighted, its text selected, and a dark
    /// veil over everything: it is still there and still has to be covered.
    func testWhateverIsDrawnOverItAsLongAsItShows() throws {
        let page = SecretPage(width: 900, secretLine: 30), scroll = page.secret.minY - 300
        let views = (0..<40).map { View(window: Self.window, scroll: scroll + ($0 > 30 ? 9 * CGFloat($0 - 30) : 0)) }
        let result = try follow(page, views) { context, index in
            let place = page.place(views[index]), flipped = CGRect(x: place.minX, y: Self.size.height - place.maxY, width: place.width, height: place.height)
            switch index {
            case 3..<10:
                context.setFillColor(CGColor(gray: 0.1, alpha: 1))
                context.fillEllipse(in: CGRect(x: flipped.minX + CGFloat(index - 3) * 20, y: flipped.minY - 6, width: 18, height: 26))
            case 10..<16:
                context.setBlendMode(.multiply)
                context.setFillColor(CGColor(srgbRed: 0.6, green: 0.8, blue: 1, alpha: 1))
                context.fill(flipped.insetBy(dx: -300, dy: -4))
            case 16..<22:
                // White letters on a dark selection.
                context.setBlendMode(.difference)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(flipped.insetBy(dx: -2, dy: -2))
            case 22..<40:
                context.setFillColor(CGColor(gray: 0, alpha: min(0.75, CGFloat(index - 21) * 0.1)))
                context.fill(CGRect(origin: .zero, size: Self.size))
            default: break
            }
        }
        assertFollowed("under things", result)
    }

    /// A menu opens over it: nothing to cover, and not lost either. When the
    /// menu closes it is there again.
    func testSomethingOpensOverIt() throws {
        let page = SecretPage(width: 900, secretLine: 30), view = View(window: Self.window, scroll: page.secret.minY - 300)
        let place = page.place(view)
        let result = try follow(page, Array(repeating: view, count: 12)) { context, index in
            guard (4..<8).contains(index) else { return }
            context.setFillColor(CGColor(gray: 0.93, alpha: 1))
            context.fill(CGRect(x: place.minX - 20, y: Self.size.height - place.maxY - 160, width: 260, height: 190))
        }
        for (index, step) in result.steps.enumerated() {
            let frame = index + 1
            if (4..<8).contains(frame) {
                if case .here = step { XCTFail("frame \(frame): nothing of it shows") }
            } else {
                guard case .here(let rect) = step else { XCTFail("frame \(frame): \(step)"); continue }
                XCTAssertEqual(rect.midY, place.midY, accuracy: 0.5)
            }
        }
    }

    /// A row that has gone under the title bar is still a row of the list. It
    /// comes back where the list says, not where a similar row is.
    /// While it is out of sight nobody can say which of the similar rows is
    /// where, and it doesn't matter: nothing is to be covered then.
    func testARowComesBackFromUnderTheTitleBar() throws {
        let page = SecretPage(width: 900, lines: 90, secretLine: 40, secret: "user0.name@company4.test", similar: true), top = page.secret.minY
        for step in [26, 13, 41] as [CGFloat] {
            let away = (0...8).map { top - 104 + CGFloat($0) * step }
            let views = (away + away.reversed().dropFirst()).map { View(window: Self.window, scroll: $0) }
            var result = try follow(page, views)
            result.wrong = []
            assertFollowed("list back and forth by \(step)", result)
        }
    }

    /// A page jumps, and only the tops of the letters are left at the window's edge. That
    /// is too little to be found, but it goes along with its page.
    func testAStripOfItGoesAlongWithItsPage() throws {
        let page = SecretPage(width: 900, secretLine: 30), planes = try PlaneFixture(Self.size)
        planes.noise = 2
        let start = View(window: Self.window, scroll: page.secret.minY - 300)
        // At the bottom of the window, and at the top.
        for (jump, rows) in [(-363, 9), (-366, 6), (313, 8), (311, 10)] {
            var view = start
            view.scroll += CGFloat(jump)
            let place = page.place(view)
            XCTAssertEqual(page.visible(view, in: Self.size)?.height, CGFloat(rows))
            let follower = try XCTUnwrap(ScreenFollower(page.place(start).insetBy(dx: -4, dy: -4), in: planes.plane { page.draw(start, showing: true, in: $0) }))
            let step = follower.step(in: try planes.plane { page.draw(view, showing: true, in: $0) }, hints: [.init(x: 0, y: 7), .init(x: 0, y: -jump)])
            XCTAssertEqual(step, .here(place.insetBy(dx: -4, dy: -4)), "\(rows) rows")
        }
    }

    /// A window fades in over a list and grows a little, and its text is read before all of
    /// that is done. Going back it goes, and what shone through it stays: that is the list.
    func testWhatShowsThroughAWindowThatFadesInIsNotIt() throws {
        let list = SecretPage(width: 1200, lines: 40, secretLine: 39, similar: true), view = View(window: CGRect(x: 40, y: 20, width: 1200, height: 760))
        for (name, dark) in [("black", 0.0), ("gray", 0.45)] {
            for noise in [0, 2] {
                for first in [0.55, 0.7, 0.85, 0.95] {
                    let planes = try PlaneFixture(Self.size)
                    planes.noise = noise
                    let center = CGPoint(x: 600, y: 380), text = "4111 1111 1111 1111", place = CGRect(x: 130, y: 322, width: Sheet.width(text, size: 21), height: 27)
                    func size(_ open: Double) -> CGFloat { 0.8 + 0.2 * open }
                    func plane(_ open: Double) throws -> LumaPlane {
                        try planes.plane { context in
                            list.draw(view, showing: true, in: context)
                            // The list's own ink, black or a lighter gray.
                            Sheet.fill(CGRect(origin: .zero, size: Self.size), gray: 1, alpha: dark, in: context)
                            guard open > 0 else { return }
                            context.translateBy(x: center.x, y: Self.size.height - center.y)
                            context.scaleBy(x: size(open), y: size(open))
                            context.translateBy(x: -center.x, y: center.y - Self.size.height)
                            context.setAlpha(open)
                            context.beginTransparencyLayer(auxiliaryInfo: nil)
                            Sheet.fill(CGRect(x: 60, y: 180, width: 700, height: 400), gray: 1, in: context)
                            for (index, line) in ["Payment", "Card number", text, "Name", "Ada Miller"].enumerated() {
                                Sheet.write(line, at: CGPoint(x: 130, y: 200 + CGFloat(index) * 61), size: 21, in: context)
                            }
                            context.endTransparencyLayer()
                        }
                    }
                    let start = CGRect(x: center.x + (place.minX - center.x) * size(first), y: center.y + (place.minY - center.y) * size(first),
                                       width: place.width * size(first), height: place.height * size(first)).insetBy(dx: -14, dy: -7)
                    let follower = try XCTUnwrap(ScreenFollower(start, in: plane(first))), what = "over \(name) text, noise \(noise), read at \(first)"
                    for open in stride(from: first - 0.13, to: 0, by: -0.13) { _ = follower.step(in: try plane(open)) }
                    for frame in 0..<8 {
                        // One or two frames more are nothing: a cover is held for longer than that.
                        if case .here(let rect) = follower.step(in: try plane(0)), frame > 1 { XCTFail("\(what): still at \(rect), \(frame + 1) frames after it came") }
                    }
                }
            }
        }
    }

    /// A text is read while it fades in, and is there in full with the next frame. Then something
    /// lies on most of it. What still looks out is twice as strong as it was at first, and it is the text.
    func testATextThatWasReadWhileItFadedInIsKnownInFull() throws {
        let text = "4111 1111 1111 1111", place = Sheet.rect(text, at: CGPoint(x: 300, y: 300), size: 21)
        for (name, over) in [("its end", CGRect(x: 350, y: 250, width: 500, height: 200)), ("its lower half", CGRect(x: 200, y: 316, width: 600, height: 200))] {
            let planes = try PlaneFixture(Self.size)
            func plane(_ alpha: Double, isHidden: Bool = false) throws -> LumaPlane {
                try planes.plane { context in
                    Sheet.fill(CGRect(origin: .zero, size: Self.size), gray: 1, in: context)
                    context.setAlpha(alpha)
                    Sheet.write(text, at: CGPoint(x: 300, y: 300), size: 21, in: context)
                    context.setAlpha(1)
                    if isHidden { Sheet.fill(over, gray: 0.8, in: context) }
                }
            }
            let follower = try XCTUnwrap(ScreenFollower(place.insetBy(dx: -14, dy: -7), in: plane(0.5)))
            for frame in [try plane(1), try plane(1), try plane(1, isHidden: true), try plane(1, isHidden: true)] {
                guard case .here(let rect) = follower.step(in: frame) else { XCTFail("lost under something that lies on \(name)"); break }
                XCTAssertTrue(rect.contains(place), "\(name): \(rect)")
            }
        }
    }

    /// Another window is dragged over it and on. It stayed where it was.
    func testAnotherWindowIsDraggedOverIt() throws {
        let page = SecretPage(width: 900, secretLine: 30), view = View(window: Self.window, scroll: page.secret.minY - 300)
        let other = SecretPage(width: 400, lines: 40, lineHeight: 22, fontSize: 13, secretLine: 3, secret: "another line of text")
        let place = page.place(view)
        for distance in [14, 60] as [CGFloat] {
            let frames = Int(900 / distance)
            let result = try follow(page, Array(repeating: view, count: frames)) { context, index in
                let window = CGRect(x: 60, y: 760 - CGFloat(index) * distance, width: 420, height: 260)
                guard window.maxY > 0 else { return }
                other.drawWindow(View(window: window, scroll: 40), in: context)
            }
            for (index, step) in result.steps.enumerated() {
                switch step {
                case .here(let rect), .hidden(let rect): XCTAssertEqual(rect.midY, place.midY, accuracy: 0.5, "frame \(index + 1) \(step)")
                case .found(let found): XCTFail("frame \(index + 1): it never moved: \(found)")
                case .gone:
                    // Only while next to nothing of the page can be seen.
                    let window = CGRect(x: 60, y: 760 - CGFloat(index + 1) * distance, width: 420, height: 260)
                    XCTAssertTrue(window.insetBy(dx: 0, dy: 40).contains(place), "frame \(index + 1)")
                }
            }
            guard case .here = result.steps.last else { XCTFail("back in sight"); continue }
        }
    }

    /// Another page in the same window.
    func testItIsGoneWhenThePageIsAnother() throws {
        let page = SecretPage(width: 900, secretLine: 30), view = View(window: Self.window, scroll: page.secret.minY - 300)
        let other = SecretPage(width: 900, lines: 70, lineHeight: 31, fontSize: 19, secretLine: 3)
        let fixture = try PlaneFixture(Self.size)
        let first = try fixture.plane { page.draw(view, showing: true, in: $0) }
        let follower = try XCTUnwrap(ScreenFollower(page.place(view).insetBy(dx: -4, dy: -4), in: first))
        let next = try fixture.plane { other.draw(View(window: Self.window, scroll: 700), showing: true, in: $0) }
        XCTAssertEqual(follower.step(in: next), .gone)
        XCTAssertNil(follower.isBack(in: next))
        // The window goes back to the page.
        XCTAssertEqual(follower.isBack(in: first)?.isAtHome, true)
        let moved = try fixture.plane { page.draw(View(window: Self.window, scroll: view.scroll - 77), showing: true, in: $0) }
        XCTAssertNil(follower.isBack(in: moved))
        let found = try XCTUnwrap(follower.find(in: moved))
        XCTAssertEqual(found.rect.midY, page.place(view).midY + 77, accuracy: 0.5)
        XCTAssertTrue(found.isAtHome)
        XCTAssertNil(follower.find(in: next))
    }

    /// The same text elsewhere is another one, unless it was the only one and
    /// its page is gone. Then nobody can know.
    func testTheSameTextIsNotTheSamePlace() throws {
        let fixture = try PlaneFixture(Self.size), copies: Set<Int> = [22, 27, 33, 38]
        for (rows, name) in [(copies, "in other rows"), ([], "on another page")] {
            let page = SecretPage(width: 900, secretLine: 30, copies: rows), view = View(window: Self.window, scroll: page.secret.minY - 300)
            let start = page.place(view).insetBy(dx: -4, dy: -4)
            let follower = try XCTUnwrap(ScreenFollower(start, in: fixture.plane { page.draw(view, showing: true, in: $0) }))
            // Another page that has the text 90 px further down.
            let other = SecretPage(width: 900, lines: 70, lineHeight: 34, secretLine: 20)
            let there = View(window: Self.window, scroll: other.secret.minY - 390)
            let elsewhere = try fixture.plane { other.draw(there, showing: true, in: $0) }
            let place = other.place(there).insetBy(dx: -4, dy: -4)
            XCTAssertEqual(follower.step(in: elsewhere), .gone, name)
            XCTAssertEqual(follower.rect, start.integral, "\(name): it stays where it was")
            let same = follower.find(in: elsewhere)
            XCTAssertEqual(same?.isAtHome, rows.isEmpty ? false : nil, name)
            if let same { XCTAssertEqual(same.rect.midY, place.midY, accuracy: 1) }
            // Its page is back, scrolled so far that only other rows show the text.
            let below = try fixture.plane { page.draw(View(window: Self.window, scroll: page.secret.maxY + 30), showing: true, in: $0) }
            XCTAssertNil(follower.find(in: below), name)
            let back = View(window: Self.window, scroll: view.scroll - 120)
            let found = try XCTUnwrap(follower.find(in: fixture.plane { page.draw(back, showing: true, in: $0) }), name)
            XCTAssertEqual(found.rect.midY, page.place(back).midY, accuracy: 0.5, name)
            XCTAssertTrue(found.isAtHome, name)
        }
    }

    func testNothingToKnowItBy() throws {
        let fixture = try PlaneFixture(CGSize(width: 320, height: 240))
        let empty = try fixture.plane { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        }
        XCTAssertNil(ScreenFollower(CGRect(x: 100, y: 100, width: 80, height: 20), in: empty))
        XCTAssertNil(ScreenFollower(CGRect(x: 400, y: 100, width: 80, height: 20), in: empty))
        XCTAssertNil(ScreenFollower(CGRect(x: 100, y: 100, width: 0, height: 0), in: empty))
    }
}

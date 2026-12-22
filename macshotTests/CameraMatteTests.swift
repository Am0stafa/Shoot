import CoreImage
import XCTest

/// Finds "people" by a rule, after a while or once a test lets it.
nonisolated final class StubSegmenter: CameraSegmenting, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private let rule: @Sendable (Int, CVPixelBuffer) throws -> CameraMask
    private let delay: TimeInterval
    private let gate: Gate?

    /// - Parameter gate: Holds back the answers until it opens, however slow the
    ///   Mac is. A frame that asks before that gives up after a second.
    init(delay: TimeInterval = 0, gate: Gate? = nil,
         rule: @escaping @Sendable (Int, CVPixelBuffer) throws -> CameraMask = { _, picture in StubSegmenter.green(in: picture) }) {
        self.delay = delay
        self.gate = gate
        self.rule = rule
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return calls }
    var patience: Double { gate?.isOpen == false ? 1 : 30 }

    func mask(of picture: CVPixelBuffer) throws -> CameraMask {
        lock.lock()
        calls += 1
        let call = calls
        lock.unlock()
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        gate?.pass()
        return try rule(call, picture)
    }

    /// Whatever is green is a person.
    static func green(in picture: CVPixelBuffer) -> CameraMask {
        mask(of: picture) { r, g, b in g > r + 40 && g > b + 40 }
    }

    /// An exact mask at a quarter of the size.
    static func mask(of picture: CVPixelBuffer, where isPerson: (_ r: Int, _ g: Int, _ b: Int) -> Bool) -> CameraMask {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let width = CVPixelBufferGetWidth(picture) / 4, height = CVPixelBufferGetHeight(picture) / 4
        let base = CVPixelBufferGetBaseAddress(picture)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(picture)
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * 4 + 2) * stride + (x * 4 + 2) * 4
                bytes[y * width + x] = isPerson(Int(base[i + 2]), Int(base[i + 1]), Int(base[i])) ? 255 : 0
            }
        }
        return CameraMask(width: width, height: height, bytes: bytes)
    }
}

/// Something a test opens when it is ready, instead of a pause that is too
/// short on a busy Mac.
nonisolated final class Gate: @unchecked Sendable {
    private let condition = NSCondition()
    private var opened = false

    var isOpen: Bool { condition.lock(); defer { condition.unlock() }; return opened }

    func open() {
        condition.lock()
        opened = true
        condition.broadcast()
        condition.unlock()
    }

    /// Returns once it is open, or after a minute: a test that forgets to
    /// open it fails instead of hanging.
    func pass() {
        let limit = Date(timeIntervalSinceNow: 60)
        condition.lock()
        while !opened, condition.wait(until: limit) {}
        condition.unlock()
    }
}

@MainActor
final class CameraMatteTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])
    private let size = CGSize(width: 160, height: 96)

    /// A blue room with a fine white pattern, and a green person in `rect`.
    private func picture(person rect: CGRect) throws -> CVPixelBuffer {
        let buffer = try RecordingMediaFixture.pixels(red: 20, green: 20, width: Int(size.width), height: Int(size.height))
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<Int(size.height) {
            for x in 0..<Int(size.width) {
                let i = y * stride + 4 * x
                let isPerson = rect.contains(CGPoint(x: x, y: y))
                let isLine = (x / 2) % 2 == 0
                (base[i], base[i + 1], base[i + 2]) = isPerson ? (0, 220, 0) : isLine ? (255, 255, 255) : (120, 0, 0)
            }
        }
        return buffer
    }

    private func pixels(_ image: CIImage, _ size: CGSize? = nil) -> RenderedFrame {
        let bounds = CGRect(origin: image.extent.origin, size: size ?? image.extent.size)
        return RenderedFrame(context.createCGImage(image, from: bounds, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
    }

    /// Alpha of a mask image.
    private func alpha(_ mask: CIImage?, _ x: Int, _ y: Int) throws -> Int {
        let mask = try XCTUnwrap(mask)
        let white = CIImage(color: .white).cropped(to: mask.extent)
            .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
            .composited(over: CIImage(color: .black).cropped(to: mask.extent))
        return pixels(white)[x, y][0]
    }

    // MARK: Masks

    func testFramesAreToldApartByWhatTheyShow() throws {
        let person = CGRect(x: 40, y: 20, width: 60, height: 76)
        let key = CameraMatte.key(of: try picture(person: person))
        XCTAssertEqual(key, CameraMatte.key(of: try picture(person: person)), "the same frame again needs no new mask")
        for (dx, dy) in [(1.0, 0.0), (0, 1), (-1, 0), (3, 2)] {
            XCTAssertNotEqual(key, CameraMatte.key(of: try picture(person: person.offsetBy(dx: dx, dy: dy))))
        }
    }

    func testExportsWaitForEveryFramesOwnMask() throws {
        let segmenter = StubSegmenter(delay: 0.02)
        let matte = CameraMatte(mode: .exact, segmenter: segmenter)
        for frame in 0..<8 {
            let picture = try picture(person: CGRect(x: 16 * frame, y: 40, width: 40, height: 56))
            let mask = try matte.mask(for: picture, transform: .identity, time: Double(frame) / 30)
            // The person's top left corner, which is only there in this frame.
            XCTAssertGreaterThan(try alpha(mask, 4 * frame + 2, 12), 250, "frame \(frame)")
            XCTAssertLessThan(try alpha(mask, 4 * frame + 2, 5), 5, "above the person in frame \(frame)")
            if frame > 0 { XCTAssertLessThan(try alpha(mask, 4 * frame - 2, 12), 40, "nothing trails behind") }
        }
        XCTAssertEqual(segmenter.count, 8)
        _ = try matte.mask(for: try picture(person: CGRect(x: 0, y: 40, width: 40, height: 56)), transform: .identity, time: 0)
        XCTAssertEqual(segmenter.count, 8, "a repeated frame reuses its mask")
    }

    func testThePreviewNeverWaitsLongAndSaysWhenTheMaskIsThere() throws {
        let model = Gate(), segmenter = StubSegmenter(gate: model)
        defer { model.open() }
        let matte = CameraMatte(mode: .preview(patience: 0.02), segmenter: segmenter)
        let arrived = expectation(description: "late mask")
        matte.onLateMask { arrived.fulfill() }
        let picture = try picture(person: CGRect(x: 40, y: 20, width: 60, height: 76))
        XCTAssertNil(try matte.mask(for: picture, transform: .identity, time: 1), "nobody knows yet")
        model.open()
        wait(for: [arrived], timeout: 60)
        XCTAssertGreaterThan(try alpha(try matte.mask(for: picture, transform: .identity, time: 1), 15, 12), 250)
        XCTAssertEqual(segmenter.count, 1)
    }

    func testALateFrameShowsTheMaskNextToIt() throws {
        let busy = Gate()
        defer { busy.open() }
        let segmenter = StubSegmenter(rule: { call, picture in
            if call > 1 { busy.pass() }
            return StubSegmenter.green(in: picture)
        })
        let matte = CameraMatte(mode: .preview(patience: 50), segmenter: segmenter)
        _ = try matte.mask(for: try picture(person: CGRect(x: 40, y: 20, width: 60, height: 76)), transform: .identity, time: 1)
        let impatient = try picture(person: CGRect(x: 44, y: 20, width: 60, height: 76))
        matte.prepare(impatient, transform: .identity, time: 1.03)
        Thread.sleep(forTimeInterval: 0.3)
        // The model has been busy for a while and stays so: no frame waits for
        // it now, however patient.
        let asked = ProcessInfo.processInfo.systemUptime
        let near = try matte.mask(for: impatient, transform: .identity, time: 1.03)
        let far = try matte.mask(for: try picture(person: CGRect(x: 0, y: 0, width: 8, height: 8)), transform: .identity, time: 9)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - asked, 40)
        XCTAssertGreaterThan(try alpha(near, 11, 12), 250, "the first frame's outline")
        XCTAssertNil(far, "an outline from eight seconds ago says nothing")
    }

    /// Whatever goes wrong, the room must not show up in a finished video.
    func testAnExportWithoutMasksFails() throws {
        struct Broken: Error {}
        let broken = CameraMatte(mode: .exact, segmenter: StubSegmenter(rule: { _, _ in throw Broken() }))
        let person = CGRect(x: 40, y: 20, width: 60, height: 76)
        XCTAssertThrowsError(try broken.mask(for: try picture(person: person), transform: .identity, time: 1)) {
            XCTAssertTrue($0 is CameraMatteError, "\($0)")
        }
        // One bad frame borrows its neighbour's mask.
        let shaky = CameraMatte(mode: .exact, segmenter: StubSegmenter(rule: { call, picture in
            if call == 2 { throw Broken() }
            return StubSegmenter.green(in: picture)
        }))
        _ = try shaky.mask(for: try picture(person: person), transform: .identity, time: 1)
        let mask = try shaky.mask(for: try picture(person: person.offsetBy(dx: 2, dy: 0)), transform: .identity, time: 1.03)
        XCTAssertGreaterThan(try alpha(mask, 15, 12), 250)
    }

    func testCancellingAnExportDoesNotWaitForItsMask() throws {
        let model = Gate(), done = Gate()
        defer { model.open(); done.open() }
        let matte = CameraMatte(mode: .exact, segmenter: StubSegmenter(rule: { _, picture in
            model.pass()
            return StubSegmenter.green(in: picture)
        }))
        let picture = try picture(person: CGRect(x: 40, y: 20, width: 60, height: 76))
        // More than once: the first may come before anybody waits.
        DispatchQueue.global().async {
            while !done.isOpen { Thread.sleep(forTimeInterval: 0.05); matte.stopWaiting() }
        }
        XCTAssertThrowsError(try matte.mask(for: picture, transform: .identity, time: 1)) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertFalse(model.isOpen)
    }

    /// A frame has one mask, however playback got to it.
    func testJumpingToAFrameSettlesOnTheMaskOfPlayingUpToIt() throws {
        func frames(_ range: ClosedRange<Int>) throws -> CameraMatte {
            // An edge that flickers from frame to frame.
            let matte = CameraMatte(mode: .exact, segmenter: StubSegmenter(rule: { _, picture in
                var mask = StubSegmenter.green(in: picture)
                let noise = CameraMatte.key(of: picture) % 60
                for i in mask.bytes.indices where mask.bytes[i] == 255 { mask.bytes[i] = 180 + UInt8(noise) }
                return mask
            }))
            for i in range { _ = try matte.mask(for: try frame(i), transform: .identity, time: Double(i) / 30) }
            return matte
        }
        func frame(_ i: Int) throws -> CVPixelBuffer { try picture(person: CGRect(x: 40 + i % 3, y: 20 + i, width: 60, height: 60)) }
        let played = try frames(0...20), jumped = try frames(20 - CameraMatte.steadyingFrames...20)
        let a = try alpha(try played.mask(for: try frame(20), transform: .identity, time: 20.0 / 30), 15, 16)
        let b = try alpha(try jumped.mask(for: try frame(20), transform: .identity, time: 20.0 / 30), 15, 16)
        XCTAssertEqual(a, b)
        XCTAssertGreaterThan(a, 100)
    }

    /// A blanket on a sofa can look like a person to the model.
    func testOnlyThePersonAndTheirHandsStay() {
        func mask(_ patches: [(CGRect, UInt8)]) -> CameraMask {
            var mask = CameraMask(width: 512, height: 384, bytes: [UInt8](repeating: 0, count: 512 * 384))
            for (rect, value) in patches {
                for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) { mask.bytes[y * 512 + x] = value } }
            }
            return mask
        }
        // With the soft edge of somebody who sits in front of a camera.
        let person: [(CGRect, UInt8)] = [(CGRect(x: 157, y: 77, width: 196, height: 307), 60), (CGRect(x: 160, y: 80, width: 190, height: 304), 240)]
        let blanket = (CGRect(x: 420, y: 200, width: 60, height: 40), UInt8(150)), haze = (CGRect(x: 20, y: 20, width: 90, height: 90), UInt8(70))
        let hand = (CGRect(x: 60, y: 250, width: 40, height: 50), UInt8(245)), speck = (CGRect(x: 480, y: 40, width: 8, height: 8), UInt8(250))
        XCTAssertEqual(CameraMatte.withoutStrays(mask(person)), mask(person))
        XCTAssertEqual(CameraMatte.withoutStrays(mask(person + [blanket, haze, hand, speck])), mask(person + [hand]))
        // Somebody else in the room is a person too.
        let colleague = (CGRect(x: 380, y: 100, width: 120, height: 168), UInt8(170))
        XCTAssertEqual(CameraMatte.withoutStrays(mask(person + [colleague])), mask(person + [colleague]))
        XCTAssertEqual(CameraMatte.withoutStrays(mask([haze])), mask([]), "nobody is there")
        let small = CameraMask(width: 5, height: 3, bytes: [UInt8](repeating: 255, count: 15))
        XCTAssertEqual(CameraMatte.withoutStrays(small), small)
    }

    /// Whether the edge moved or only shimmers is told by the picture.
    func testSteadyingDampsShimmerButNotMovement() {
        func sight(_ mask: [UInt8], _ brightness: [UInt8]) -> CameraSight {
            CameraSight(mask: CameraMask(width: mask.count, height: 1, bytes: mask), brightness: brightness)
        }
        // Nothing moves: an edge pixel that shimmers around 128 ends up near it.
        let still: [UInt8] = [90, 20, 200], noisy: [UInt8] = [93, 18, 201]
        let steady = CameraMatte.steady(sight([168, 0, 255], still), by: [sight([92, 0, 255], noisy), sight([164, 0, 255], still),
                                                                          sight([90, 0, 255], noisy), sight([160, 0, 255], still)])
        XCTAssertLessThan(abs(Int(steady.bytes[0]) - 128), 20)
        XCTAssertEqual(Array(steady.bytes[1...]), [0, 255])
        // Where an arm was a frame ago there is nothing now, and the reverse.
        let moved = CameraMatte.steady(sight([0, 255], [40, 180]), by: Array(repeating: sight([255, 0], [180, 40]), count: 5))
        XCTAssertEqual(moved.bytes, [0, 255])
        // Another size, after a change of camera: left alone.
        XCTAssertEqual(CameraMatte.steady(sight([10, 20], [1, 1]), by: [sight([200], [1])]).bytes, [10, 20])
        XCTAssertEqual(CameraMatte.steady(sight([10, 20], []), by: [sight([200, 200], [1, 1])]).bytes, [10, 20])
    }

    func testBrightnessIsMeasuredUnderEveryPixelOfTheMask() throws {
        let person = CGRect(x: 40, y: 24, width: 80, height: 48)
        let bytes = CameraMatte.brightness(of: try picture(person: person), width: 40, height: 24)
        XCTAssertEqual(bytes.count, 40 * 24)
        XCTAssertGreaterThan(Int(bytes[12 * 40 + 20]), Int(bytes[1 * 40 + 1]) + 40, "the green person is brighter than the room")
        XCTAssertEqual(bytes[12 * 40 + 11], bytes[12 * 40 + 28])
    }

    // MARK: Before an export

    /// The first time on a Mac the model may have to be compiled.
    func testAnExportLetsTheModelLoadBeforeItsFirstFrame() async throws {
        let picture = try picture(person: CGRect(x: 40, y: 20, width: 60, height: 76))
        let stuck = Gate(), model = Gate()
        defer { stuck.open(); model.open() }
        XCTAssertThrowsError(try CameraMatte(mode: .exact, segmenter: StubSegmenter(gate: stuck)).mask(for: picture, transform: .identity, time: 0),
                             "longer than a frame may take") { XCTAssertTrue($0 is CameraMatteError, "\($0)") }
        let segmenter = StubSegmenter(gate: model), ready = CameraMatte(mode: .exact, segmenter: segmenter)
        var isReady = false
        let waiting = Task { try await ready.warmUp(); isReady = true }
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertFalse(isReady)
        model.open()
        try await waiting.value
        XCTAssertEqual(segmenter.count, 1)
        XCTAssertGreaterThan(try alpha(try ready.mask(for: picture, transform: .identity, time: 0), 15, 12), 250)
        XCTAssertLessThan(VisionPersonSegmenter().patience, MediaExportPump.stallLimit, "a frame fails with its own message")
    }

    func testNobodyWaitsForAModelThatDoesNotCome() async throws {
        let model = Gate()
        defer { model.open() }
        let cancelled = CameraMatte(mode: .exact, segmenter: StubSegmenter(gate: model))
        let waiting = Task { try await cancelled.warmUp() }
        try await Task.sleep(nanoseconds: 100_000_000)
        waiting.cancel()
        do { try await waiting.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        let hung = CameraMatte(mode: .exact, segmenter: StubSegmenter(gate: model))
        do { try await hung.warmUp(limit: 0.1); XCTFail("no answer") } catch { XCTAssertTrue(error is CameraMatteError, "\(error)") }
        XCTAssertFalse(model.isOpen)
    }

    func testATurnedCameraIsSegmentedUpright() throws {
        // Stored lying on its side, as a phone would: turned left to stand up.
        let stored = try picture(person: CGRect(x: 0, y: 0, width: 160, height: 48))
        let turn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0)
        let matte = CameraMatte(mode: .exact, segmenter: StubSegmenter(rule: { _, picture in
            XCTAssertLessThan(CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
            return StubSegmenter.green(in: picture)
        }))
        let mask = try XCTUnwrap(matte.mask(for: stored, transform: turn, time: 0))
        let upright = pixels(CIImage(cvPixelBuffer: stored).transformed(by: turn))
        XCTAssertEqual([upright.width, upright.height], [96, 160])
        XCTAssertEqual(mask.extent.size, CGSize(width: 24, height: 40))
        for x in [4, 19] {
            XCTAssertEqual(upright[x * 4, 80][1] > 150 && upright[x * 4, 80][0] < 100, try alpha(mask, x, 20) > 128, "at \(x)")
        }
    }

    // MARK: Pictures

    private func detail(_ frame: RenderedFrame, x: Range<Int>, y: Int) -> Int {
        let values = x.map { frame[$0, y][0] }
        return (values.max() ?? 0) - (values.min() ?? 0)
    }

    func testBlurSoftensTheRoomAndLeavesThePersonAlone() throws {
        let picture = try picture(person: CGRect(x: 60, y: 24, width: 48, height: 72))
        let layer = VideoWebcamLayer(trackID: 1, style: style { $0.background = .blur }, uprightTransform: .identity, uprightSize: size,
                                     matte: CameraMatte(mode: .exact, segmenter: StubSegmenter()))
        let original = pixels(CIImage(cvPixelBuffer: picture))
        let image = pixels(try XCTUnwrap(layer.picture(picture, time: 0)))
        XCTAssertEqual([image.width, image.height], [160, 96])
        XCTAssertGreaterThan(detail(original, x: 10..<40, y: 30), 200)
        XCTAssertLessThan(detail(image, x: 10..<40, y: 30), 40, "the pattern is gone")
        for (x, y) in [(84, 60), (70, 40), (100, 90)] {
            for c in 0..<3 { XCTAssertEqual(image[x, y][c], original[x, y][c], accuracy: 3) }
        }
        // Next to the person the room has the room's colour, not a green glow.
        for x in [48, 118] {
            XCTAssertLessThan(abs(image[x, 60][1] - image[20, 60][1]), 14, "at \(x): \(image[x, 60]) against \(image[20, 60])")
        }
        // Stronger is softer.
        let weak = pixels(CameraBackdrop.blurred(CIImage(cvPixelBuffer: picture), person: nil, strength: 0))
        let strong = pixels(CameraBackdrop.blurred(CIImage(cvPixelBuffer: picture), person: nil, strength: 1))
        XCTAssertGreaterThan(detail(weak, x: 40..<80, y: 60), detail(strong, x: 40..<80, y: 60) + 20)
    }

    func testWithoutAMaskNothingOfTheRoomShows() throws {
        let picture = try picture(person: CGRect(x: 60, y: 24, width: 48, height: 72))
        let model = Gate()
        defer { model.open() }
        func shown(_ background: VideoCameraStyle.Background) throws -> CIImage? {
            let slow = CameraMatte(mode: .preview(patience: 0.001), segmenter: StubSegmenter(gate: model))
            return try VideoWebcamLayer(trackID: 1, style: style { $0.background = background }, uprightTransform: .identity,
                                        uprightSize: size, matte: slow).picture(picture, time: 0)
        }
        XCTAssertNil(try shown(.remove))
        XCTAssertLessThan(detail(pixels(try XCTUnwrap(shown(.blur))), x: 10..<40, y: 30), 40)
        XCTAssertGreaterThan(detail(pixels(try XCTUnwrap(shown(.original))), x: 10..<40, y: 30), 200)
    }

    func testRemovingTheBackgroundLeavesOnlyThePerson() throws {
        let picture = try picture(person: CGRect(x: 60, y: 24, width: 48, height: 72))
        let layer = VideoWebcamLayer(trackID: 1, style: style { $0.background = .remove }, uprightTransform: .identity, uprightSize: size,
                                     matte: CameraMatte(mode: .exact, segmenter: StubSegmenter()))
        let cut = try XCTUnwrap(layer.picture(picture, time: 0))
        XCTAssertEqual(cut.extent, CGRect(origin: .zero, size: size), "its place in the bubble doesn't depend on the mask")
        let onRed = pixels(cut.composited(over: CIImage(color: .red).cropped(to: cut.extent)))
        for point in [(5, 5), (30, 60), (56, 60), (112, 60), (150, 90), (84, 12)] {
            XCTAssertEqual(onRed[point.0, point.1], [255, 0, 0], "\(point)")
        }
        XCTAssertGreaterThan(onRed[84, 60][1], 200)
        XCTAssertLessThan(onRed[84, 60][0], 40)
    }

    private func style(_ edit: (inout VideoCameraStyle) -> Void) -> VideoCameraStyle {
        var style = VideoCameraStyle()
        edit(&style)
        return style
    }
}

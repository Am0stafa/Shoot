import AVFoundation
import Cocoa
import XCTest

/// Remove Pauses keeps what visibly happens on screen even without recorded
/// pointer or keystroke data. The detector must see real changes (a window
/// appearing, slow progress, a menu closing again) and ignore what doesn't
/// change (idle heartbeat frames, compression noise) or only repeats itself
/// (a blinking caret).
final class ScreenChangeDetectorTests: XCTestCase {
    private typealias Thumbnail = ScreenChangeDetector.Thumbnail

    /// A 40×24 gray screen with blocks (x, y, width, height, luma) on it.
    private func screen(_ blocks: [(Int, Int, Int, Int, UInt8)] = []) -> Thumbnail {
        var luma = [UInt8](repeating: 120, count: 40 * 24)
        for (x, y, width, height, value) in blocks {
            for row in y..<(y + height) { for column in x..<(x + width) { luma[row * 40 + column] = value } }
        }
        return Thumbnail(width: 40, height: 24, luma: luma)
    }

    private func changes(_ frames: [(Double, Thumbnail)]) -> [Double] {
        var tracker = ScreenChangeDetector.Tracker()
        return frames.filter { tracker.isChange($0.1, at: $0.0) }.map(\.0)
    }

    private func thumbnail(_ plane: [UInt8], width: Int, height: Int, bytesPerRow: Int,
                           crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) throws -> Thumbnail {
        try XCTUnwrap(plane.withUnsafeBufferPointer {
            ScreenChangeDetector.thumbnail(luma: $0.baseAddress!, width: width, height: height,
                                           bytesPerRow: bytesPerRow, crop: crop)
        })
    }

    // MARK: Tracker

    func testAStillScreenAndItsHeartbeatFramesAreNoChange() {
        let still = screen([(5, 5, 10, 4, 240)])
        XCTAssertEqual(changes((0..<10).map { (Double($0), still) }), [])
    }

    func testAWindowAppearingIsAChange() {
        let window = screen([(10, 4, 20, 14, 30)])
        XCTAssertEqual(changes([(0, screen()), (1, screen()), (1.4, window), (2.4, window)]), [1.4])
    }

    func testCompressionNoiseIsNoChange() {
        var noisy = screen().luma
        for i in stride(from: 0, to: noisy.count, by: 3) { noisy[i] += UInt8(ScreenChangeDetector.lumaThreshold) }
        XCTAssertEqual(changes([(0, screen()), (0.5, Thumbnail(width: 40, height: 24, luma: noisy))]), [])
    }

    func testSlowProgressAddsUpUntilItCounts() {
        // A bar grows a pixel a frame: no frame differs much from the last,
        // but the growth counts each time it has added up since the state
        // that counted before.
        let frames = (0...10).map { step in (Double(step) / 10, screen([(2, 20, step, 1, 250)])) }
        let enough = ScreenChangeDetector.minChangedPixels
        XCTAssertEqual(changes(frames), stride(from: enough, through: 10, by: enough).map { Double($0) / 10 })
    }

    /// A strip of a 14-inch laptop's screen (3024 pixels wide) with a line of
    /// 13-point text on it.
    private func screen(showing text: String) throws -> Thumbnail {
        let width = 3024, height = 60
        var plane = [UInt8](repeating: 255, count: width * height)
        try plane.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.scaleBy(x: 2, y: 2)
            context.textPosition = CGPoint(x: 100, y: 10)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text,
                attributes: [.font: NSFont.systemFont(ofSize: 13)])), context)
        }
        return try thumbnail(plane, width: width, height: height, bytesPerRow: width)
    }

    /// With keystroke display off, or in a video from elsewhere, typing shows
    /// only as characters appearing. Someone typing slowly while not speaking
    /// must not lose the moments between keystrokes: the text would jump.
    func testSlowTypingWithoutKeystrokeDataIsKeptWhole() throws {
        let text = "git commit -m \"Fix the login form\""
        let states = try (0...text.count).map { try screen(showing: String(text.prefix($0))) }
        // From a practised typist to two keys a second.
        for interval in [0.2, 0.35, 0.5] {
            let found = changes(states.enumerated().map { (Double($0.offset) * interval, $0.element) })
            let end = Double(text.count) * interval
            // The whole time is one planned pause: nobody speaks.
            let cuts = PauseTrimmer.excluding(PauseTrimmer.ranges(around: found), from: [(0, end)]).cuts
            // The first character alone can be too small to notice.
            let typing = (interval * 2, end)
            XCTAssertFalse(cuts.contains { $0.1 > typing.0 && $0.0 < typing.1 },
                           "a key every \(interval) s lost \(cuts), changes seen at \(found)")
        }
    }

    func testABlinkingCaretStopsCountingAfterOneCycle() {
        let on = screen([(20, 8, 1, 8, 20)]), off = screen()
        var frames: [(Double, Thumbnail)] = [(0, off)]
        for i in 1...20 { frames.append((Double(i) * 0.53, i % 2 == 1 ? on : off)) }
        // On, then the first return of each state; after that it's a cycle.
        XCTAssertEqual(changes(frames), [1, 2, 3].map { Double($0) * 0.53 })
    }

    func testAMenuThatOpensAndClosesIsTwoChanges() {
        let closed = screen(), open = screen([(4, 2, 12, 16, 250)])
        XCTAssertEqual(changes([(0, closed), (1, open), (1.8, open), (1.9, closed), (2.5, closed)]), [1, 1.9])
    }

    func testAStateGoneForAWhileIsNewWhenItComesBack() {
        let a = screen(), b = screen([(0, 0, 10, 10, 250)])
        XCTAssertEqual(changes([(0, a), (1, b), (1.5, a), (2, a), (3, a), (4, a), (5, b)]), [1, 1.5, 5])
    }

    // MARK: Thumbnails

    func testThumbnailsAverageSquareBlocksOfTheLumaPlane() throws {
        // 640 wide, rows padded to 700 bytes: left half 0, right half 200.
        let width = 640, height = 4, bytesPerRow = 700
        var plane = [UInt8](repeating: 99, count: bytesPerRow * height)
        for y in 0..<height { for x in 0..<width { plane[y * bytesPerRow + x] = x < 320 ? 0 : 200 } }
        let thumb = try thumbnail(plane, width: width, height: height, bytesPerRow: bytesPerRow)
        XCTAssertEqual(thumb.width, ScreenChangeDetector.maxThumbnailWidth)
        XCTAssertEqual(thumb.height, 2)
        XCTAssertEqual(thumb.luma[159], 0)
        XCTAssertEqual(thumb.luma[160], 200)
        XCTAssertEqual(thumb.luma[2 * 320 - 1], 200)
    }

    func testEveryBlockIsTheAverageOfItsPixels() throws {
        // Sizes and crops that leave narrower and lower blocks at the edges.
        for (width, height, crop) in [(1920, 90, CGRect(x: 0, y: 0, width: 1, height: 1)), (1003, 77, CGRect(x: 0, y: 0, width: 1, height: 1)),
                                      (700, 50, CGRect(x: 0.1, y: 0.2, width: 0.77, height: 0.6)), (31, 9, CGRect(x: 0, y: 0, width: 1, height: 1))] {
            let bytesPerRow = width + 13
            let plane = (0..<bytesPerRow * height).map { UInt8(truncatingIfNeeded: ($0 &* 40503 &+ 17) >> 7) }
            let thumb = try thumbnail(plane, width: width, height: height, bytesPerRow: bytesPerRow, crop: crop)
            let region = ScreenChangeDetector.pixelRegion(crop: crop, width: width, height: height)
            let block = (region.x.count + ScreenChangeDetector.maxThumbnailWidth - 1) / ScreenChangeDetector.maxThumbnailWidth
            var expected: [UInt8] = []
            for top in stride(from: region.y.lowerBound, to: region.y.upperBound, by: block) {
                for left in stride(from: region.x.lowerBound, to: region.x.upperBound, by: block) {
                    let pixels = (top..<min(top + block, region.y.upperBound)).flatMap { y in
                        (left..<min(left + block, region.x.upperBound)).map { Int(plane[y * bytesPerRow + $0]) }
                    }
                    expected.append(UInt8(pixels.reduce(0, +) / pixels.count))
                }
            }
            XCTAssertEqual(thumb.luma, expected, "\(width) × \(height)")
        }
    }

    func testOnlyTheCroppedPartOfTheFrameCounts() throws {
        // A clock ticking in the menu bar, cropped out of the edit.
        let width = 100, height = 100
        let before = [UInt8](repeating: 50, count: width * height)
        var after = before
        for y in 0..<10 { for x in 80..<100 { after[y * width + x] = 250 } }
        let crop = CGRect(x: 0, y: 0.2, width: 1, height: 0.8)
        XCTAssertFalse(ScreenChangeDetector.differs(
            try thumbnail(before, width: width, height: height, bytesPerRow: width, crop: crop),
            try thumbnail(after, width: width, height: height, bytesPerRow: width, crop: crop)))
        XCTAssertTrue(ScreenChangeDetector.differs(
            try thumbnail(before, width: width, height: height, bytesPerRow: width),
            try thumbnail(after, width: width, height: height, bytesPerRow: width)))
    }

    func testSpansAreReadWithTheirHistoryAndJoinedWhereTheyMeet() {
        let spans = ScreenChangeDetector.readSpans(for: [(10, 12), (1, 2), (13, 15), (30, 31)])
        XCTAssertEqual(spans.map { [$0.0, $0.1] }, [[0, 2], [8, 15], [28, 31]])
    }

    // MARK: A real file

    private func frame(width: Int, height: Int, window: Bool, caret: Bool) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &result), kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        func gray(_ value: UInt32) -> UInt32 { 0xFF00_0000 | value << 16 | value << 8 | value }
        for y in 0..<height {
            let row = (base + y * stride).assumingMemoryBound(to: UInt32.self)
            row.update(repeating: gray(220), count: width)
            if window, (60..<300).contains(y) { (row + 80).update(repeating: gray(40), count: 320) }
            if caret, (320..<344).contains(y) { (row + 500).update(repeating: gray(20), count: 4) }
        }
        return buffer
    }

    func testChangesAreFoundInAnEncodedRecording() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // 10 s at 10 fps: still, a window appears at 3.0 s, and from 5.8 s a
        // caret blinks every half second until the end.
        let url = directory.appendingPathComponent("screen.mp4")
        let width = 640, height = 400
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: VideoEncodingSettings.outputSettings(
            width: width, height: height, fps: 10, codec: .h264, quality: .high))
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<100 {
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            let caret = index >= 58 && ((index - 58) / 5) % 2 == 0
            XCTAssertTrue(adaptor.append(try frame(width: width, height: height, window: index >= 30, caret: caret),
                                         withPresentationTime: CMTime(value: Int64(index), timescale: 10)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 100, timescale: 10))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let shares = Locked<[Double]>([])
        let found = try await ScreenChangeDetector.changeTimes(.init(asset: asset, track: track,
            spans: [(2.5, 4.0), (7.0, 9.5)], crop: CGRect(x: 0, y: 0, width: 1, height: 1), lease: nil)) { shares.value.append($0) }
        // Both spans are one way to go, forward and to its end.
        XCTAssertEqual(shares.value, shares.value.sorted())
        XCTAssertGreaterThan(shares.value.count, 10)
        XCTAssertGreaterThan(shares.value.last ?? 0, 0.9)
        XCTAssertLessThanOrEqual(shares.value.last ?? 2, 1)
        // The window, once.
        let window = found.filter { (2.5...4.0).contains($0) }
        XCTAssertEqual(window.count, 1, "\(found)")
        XCTAssertEqual(window.first ?? -1, 3.0, accuracy: 0.01)
        // The caret's first cycle falls in the read-ahead before 7 s; after
        // that its blinking is no change.
        XCTAssertTrue(found.filter { $0 >= 7.0 }.isEmpty, "\(found)")
        XCTAssertFalse(found.filter { (5.0..<7.0).contains($0) }.isEmpty, "the caret appearing is a change: \(found)")
    }
}

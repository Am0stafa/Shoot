import AVFoundation
import VideoToolbox
import XCTest

/// A window on a desktop with a page of text, one line of it with a secret.
/// The page scrolls and the window moves by whole pixels, as on a screen.
nonisolated final class SecretPage: @unchecked Sendable {
    /// Where the window is, in pixels of the frame from its top-left corner,
    /// and how far its page has scrolled.
    struct View: Equatable {
        var window: CGRect
        var scroll: CGFloat = 0
    }

    static let titleBar: CGFloat = 28

    let width: Int, height: Int
    /// The secret on the page, from the page's top-left corner. Its pixels
    /// stay inside of it.
    private(set) var secret = CGRect.zero
    private let shown: CGImage, hidden: CGImage

    /// - Parameters:
    ///   - lines: How many lines the page has.
    ///   - similar: Every line reads almost the same, like the rows of a list.
    ///   - copies: Lines that show the same text as the secret. They always do.
    init(width: Int = 480, lines: Int = 60, lineHeight: CGFloat = 26, fontSize: CGFloat = 15, secretLine: Int = 12,
         secret text: String = "jane.roe@example.com", similar: Bool = false, copies: Set<Int> = [], dark: Bool = false) {
        self.width = width
        height = Int(CGFloat(lines) * lineHeight)
        let ink = dark ? NSColor(white: 0.9, alpha: 1) : NSColor.black, paper = CGColor(gray: dark ? 0.12 : 1, alpha: 1)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: ink]
        let before = "Contact "
        let x = 16 + (before as NSString).size(withAttributes: attributes).width
        let size = (text as NSString).size(withAttributes: attributes)
        secret = CGRect(x: x, y: CGFloat(secretLine) * lineHeight + 3, width: size.width, height: size.height).insetBy(dx: -1, dy: -1).integral
        func page(_ showing: Bool, _ width: Int, _ height: Int) -> CGImage {
            let context = Self.context(width, height)
            context.setFillColor(paper)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            for line in 0..<lines {
                let y = CGFloat(line) * lineHeight + 3
                if line == secretLine {
                    (before as NSString).draw(at: CGPoint(x: 16, y: y), withAttributes: attributes)
                    if showing { (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attributes) }
                    (" for access" as NSString).draw(at: CGPoint(x: x + size.width, y: y), withAttributes: attributes)
                } else {
                    let words = copies.contains(line) ? before + text + " again, \(line * 37)"
                        : similar ? "Contact user\(line % 10).name@company\(line / 10).test for access"
                        : (0..<9).map { String(UInt32(truncatingIfNeeded: (line &* 7919 &+ $0 &* 104_729) &* 2_654_435_761), radix: 36) }.joined(separator: " ")
                    (words as NSString).draw(at: CGPoint(x: 16, y: y), withAttributes: attributes)
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            return context.makeImage()!
        }
        shown = page(true, width, height)
        hidden = page(false, width, height)
    }

    static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    }

    private static func body(_ view: View) -> CGRect {
        CGRect(x: view.window.minX, y: view.window.minY + titleBar, width: view.window.width, height: view.window.height - titleBar)
    }

    /// - Parameter showing: Whether the secret is there, or nothing in its place.
    func draw(_ view: View, showing: Bool, in context: CGContext, desktop: CGColor = CGColor(srgbRed: 0.16, green: 0.3, blue: 0.42, alpha: 1)) {
        let frame = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        context.setFillColor(desktop)
        context.fill(frame)
        drawWindow(view, showing: showing, in: context)
    }

    /// Only the window, over whatever is there.
    func drawWindow(_ view: View, showing: Bool = true, in context: CGContext) {
        let frame = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: frame.height - r.maxY, width: r.width, height: r.height) }
        context.setFillColor(CGColor(gray: 0.8, alpha: 1))
        context.fill(flipped(view.window))
        for (index, gray) in [0.3, 0.5, 0.6].enumerated() {
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fillEllipse(in: flipped(CGRect(x: view.window.minX + 10 + CGFloat(index) * 18, y: view.window.minY + 8, width: 12, height: 12)))
        }
        context.saveGState()
        let body = Self.body(view)
        context.clip(to: flipped(body))
        context.interpolationQuality = view.scroll == view.scroll.rounded() ? .none : .high
        context.draw(showing ? shown : hidden, in: flipped(CGRect(x: body.minX, y: body.minY - view.scroll, width: CGFloat(width), height: CGFloat(height))))
        context.restoreGState()
    }

    /// Where the secret is in the frame, in sight or not.
    func place(_ view: View) -> CGRect {
        let body = Self.body(view)
        return secret.offsetBy(dx: body.minX, dy: body.minY - view.scroll)
    }

    /// The part of it that is in sight in a frame of `size`.
    func visible(_ view: View, in size: CGSize) -> CGRect? {
        let part = place(view).intersection(Self.body(view)).intersection(CGRect(origin: .zero, size: size))
        return part.isNull || part.width < 1 || part.height < 1 ? nil : part
    }
}

nonisolated extension SecretPage {
    /// Three seconds in which a page does everything pages do: the secret
    /// scrolls into sight, stands still, jumps, goes with its window, and
    /// leaves under the title bar.
    static let journeySize = CGSize(width: 640, height: 400), journeyFrames = 90

    static func journey(_ frame: Int) -> View {
        var view = View(window: CGRect(x: 60, y: 50, width: 480, height: 300))
        view.scroll = CGFloat(6 * min(max(0, frame - 9), 21))
        if frame >= 46 { view.scroll += 45 }
        let moved = CGFloat(min(max(0, frame - 46), 14))
        view.window.origin = CGPoint(x: 60 + 5 * moved, y: 50 - 3 * moved)
        view.scroll += CGFloat(17 * max(0, frame - 60))
        return view
    }

    /// The frames of the journey in which some of the secret is in sight.
    var journeyInSight: [Int] { (0..<Self.journeyFrames).filter { visible(Self.journey($0), in: Self.journeySize) != nil } }

    /// Where the secret is in one of them, as a cover over it is stored.
    func journeyPlace(_ frame: Int, padding: CGFloat = 4) -> CGRect {
        let place = place(Self.journey(frame)).insetBy(dx: -padding, dy: -padding), size = Self.journeySize
        return CGRect(x: place.minX / size.width, y: place.minY / size.height, width: place.width / size.width, height: place.height / size.height)
    }
}

/// Text at a place, from the frame's top-left corner.
nonisolated enum Sheet {
    static func width(_ text: String, size: CGFloat = 15) -> CGFloat { (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width }

    /// What a text covers. Its pixels stay inside of it.
    static func rect(_ text: String, at point: CGPoint, size: CGFloat = 15) -> CGRect {
        CGRect(x: point.x, y: point.y, width: width(text, size: size), height: (size * 1.25).rounded(.up)).insetBy(dx: -1, dy: -1).integral
    }

    static func write(_ text: String, at point: CGPoint, size: CGFloat = 15, ink: NSColor = .black, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        (text as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: ink])
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }

    static func fill(_ rect: CGRect, gray: CGFloat, alpha: CGFloat = 1, in context: CGContext) {
        context.setFillColor(CGColor(gray: gray, alpha: alpha))
        context.fill(CGRect(x: rect.minX, y: CGFloat(context.height) - rect.maxY, width: rect.width, height: rect.height))
    }
}

/// Two recordings that differ in nothing but a secret: one shows it, in the
/// other it was never there. An edit that hides it makes exactly the same
/// pictures from both.
@MainActor
enum TwinFixture {
    /// Every pixel is stored as it was drawn, so a secret changes nothing
    /// around itself: no codec spreads it over a block or into later frames.
    static func movie(in directory: URL, size: CGSize, fps: Int = 30, times: [Double]? = nil, frames: Int,
                      draw: (CGContext, Int) -> Void) async throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + ".mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.metadata = VideoFrameCadence.metadata(for: CMTime(value: 1, timescale: CMTimeScale(fps)))
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
        input.mediaTimeScale = 60_000
        writer.add(input)
        XCTAssertTrue(writer.startWriting(), String(describing: writer.error))
        writer.startSession(atSourceTime: .zero)
        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        let transfer = try XCTUnwrap(session)
        func time(_ index: Int) -> CMTime {
            guard let times, index < times.count else { return CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps)) }
            return CMTime(seconds: times[index], preferredTimescale: 60_000)
        }
        for index in 0..<frames {
            let picture = try ExportFixture.picture(size) { draw($0, index) }
            var stored: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_422YpCbCr8,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &stored)
            let pixels = try XCTUnwrap(stored)
            for (key, value) in [(kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
                                 (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                                 (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2)] {
                CVBufferSetAttachment(pixels, key, value, .shouldPropagate)
            }
            XCTAssertEqual(VTPixelTransferSessionTransferImage(transfer, from: picture, to: pixels), noErr)
            var format: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
            let next = index + 1 < frames ? time(index + 1) : time(index) + CMTime(value: 1, timescale: CMTimeScale(fps))
            var timing = CMSampleTimingInfo(duration: next - time(index), presentationTimeStamp: time(index), decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: try XCTUnwrap(format),
                                                     sampleTiming: &timing, sampleBufferOut: &sample)
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            XCTAssertTrue(input.append(try XCTUnwrap(sample)), String(describing: writer.error))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, String(describing: writer.error))
        return url
    }

    /// The recording with the secret and the one without, each open in an
    /// editor of its own.
    /// - Parameters:
    ///   - webcam: As takes with a webcam file.
    ///   - drawWebcam: What it shows, in 320 by 200 pixels, instead of one color.
    static func documents(in directory: URL, size: CGSize, fps: Int = 30, times: [Double]? = nil, frames: Int, webcam: Bool = false,
                          drawWebcam: ((CGContext, Int, Bool) -> Void)? = nil,
                          draw: (CGContext, Int, Bool) -> Void) async throws -> (secret: VideoEditorDocument, clean: VideoEditorDocument) {
        var documents: [VideoEditorDocument] = []
        var camera: URL?
        if webcam, drawWebcam == nil {
            camera = try await RecordingMediaFixture.mixedMovie(in: directory, size: CGSize(width: 192, height: 192), frameCount: frames) {
                try RecordingMediaFixture.pixels(red: UInt8(40 + $0), green: 90, width: 192, height: 192)
            }
        }
        for showing in [true, false] {
            let recorded = try await movie(in: directory, size: size, fps: fps, times: times, frames: frames) { draw($0, $1, showing) }
            if let drawWebcam {
                camera = try await movie(in: directory, size: CGSize(width: 320, height: 200), fps: fps, frames: frames) { drawWebcam($0, $1, showing) }
            }
            guard let camera else {
                documents.append(try await ExportFixture.document(recorded, in: directory))
                continue
            }
            let library = directory.appendingPathComponent("recordings"), folder = library.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let take = folder.appendingPathComponent("Recording.mp4")
            try FileManager.default.moveItem(at: recorded, to: take)
            try FileManager.default.copyItem(at: camera, to: folder.appendingPathComponent(VideoCameraRecorder.filename))
            let snapshot = try VideoSourceSnapshot.prepare(url: take, deleteOnClose: false, workspaceRoot: directory.appendingPathComponent("working"),
                                                           recordingRoot: library, cleanupQueue: DispatchQueue(label: "macshot.tests.twins"))
            let prepared = try await PreparedVideoSource.load(snapshot)
            let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                               externalProjectsRoot: directory.appendingPathComponent("projects"), recordingsRoot: library)
            XCTAssertNotNil(document.cameraURL)
            documents.append(document)
        }
        // Whatever look this Mac remembers.
        for document in documents { document.edit([.render]) { $0.look = VideoLook() } }
        return (documents[0], documents[1])
    }

    struct Difference: CustomStringConvertible {
        /// On the finished video's clock.
        let time: Double
        /// Around every pixel that isn't the same, from the top-left corner.
        let rect: CGRect
        /// The largest difference of a color, of 255.
        var most = 0
        var description: String { String(format: "%.4f s: ", time) + "\(rect), by \(most)" }
    }

    /// Where the finished videos of two editors differ, compared before they
    /// are encoded, pixel by pixel in every frame.
    static func differences(_ a: VideoEditorDocument, _ b: VideoEditorDocument, settings: VideoExportSettings = VideoExportSettings(),
                            file: StaticString = #filePath, line: UInt = #line) throws -> (all: [Difference], frames: Int) {
        func look() throws -> (all: [Difference], frames: Int) {
            do {
                return try compare(a, b, settings, file, line)
            } catch MediaExportPump.ExportError.stalled {
                print("Two films are compared again: reading one got stuck.")
                return try compare(a, b, settings, file, line)
            }
        }
        let first = try look()
        // A few frames can differ although nothing of the secret shows, and
        // the same films are the same when they are looked at again:
        // AVFoundation hands over a frame of another moment about once in a
        // hundred thousand, and the first film a process draws has two or
        // three frames that are one level of 255 off.
        guard (1...5).contains(first.all.count) else { return first }
        print("Two films are compared again: \(first.all)")
        return try look()
    }

    private static func compare(_ a: VideoEditorDocument, _ b: VideoEditorDocument, _ settings: VideoExportSettings,
                                _ file: StaticString, _ line: UInt) throws -> (all: [Difference], frames: Int) {
        let films = try [a, b].map { document -> (reader: AVAssetReader, samples: WatchedReads) in
            let exporter = VideoEditorExporter(document: document)
            let prepared = try exporter.prepare(exporter.options(for: settings), includeAudio: false, frameDuration: exporter.frameDuration(for: settings))
            let reader = try AVAssetReader(asset: prepared.processed.composition)
            let output = AVAssetReaderVideoCompositionOutput(
                videoTracks: [prepared.processed.videoTrack] + VideoEditorExporter.additionalVideoTracks(prepared.processed),
                videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            output.videoComposition = prepared.composition
            reader.add(output)
            XCTAssertTrue(reader.startReading(), String(describing: reader.error), file: file, line: line)
            return (reader, WatchedReads(output, of: reader, limit: 30))
        }
        var result: [Difference] = [], frames = 0
        while true {
            let more = try autoreleasepool { () -> Bool in
                let samples = try films.map { try $0.samples.next() }
                guard let first = samples[0], let second = samples[1] else {
                    XCTAssertTrue(samples.allSatisfy { $0 == nil }, "one film is shorter", file: file, line: line)
                    return false
                }
                XCTAssertEqual(first.presentationTimeStamp, second.presentationTimeStamp, file: file, line: line)
                let rect = try difference(XCTUnwrap(first.imageBuffer), XCTUnwrap(second.imageBuffer))
                if let rect {
                    result.append(Difference(time: first.presentationTimeStamp.seconds, rect: rect, most: try most(XCTUnwrap(first.imageBuffer), XCTUnwrap(second.imageBuffer), in: rect)))
                }
                frames += 1
                return true
            }
            if !more { break }
        }
        for film in films { XCTAssertEqual(film.reader.status, .completed, String(describing: film.reader.error), file: file, line: line) }
        XCTAssertGreaterThan(frames, 0, file: file, line: line)
        return (result, frames)
    }

    private static func most(_ a: CVPixelBuffer, _ b: CVPixelBuffer, in rect: CGRect) throws -> Int {
        for buffer in [a, b] { CVPixelBufferLockBaseAddress(buffer, .readOnly) }
        defer { for buffer in [a, b] { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) } }
        let first = try XCTUnwrap(CVPixelBufferGetBaseAddress(a)).assumingMemoryBound(to: UInt8.self)
        let second = try XCTUnwrap(CVPixelBufferGetBaseAddress(b)).assumingMemoryBound(to: UInt8.self)
        var most = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            let left = first + y * CVPixelBufferGetBytesPerRow(a), right = second + y * CVPixelBufferGetBytesPerRow(b)
            for x in Int(rect.minX) * 4..<Int(rect.maxX) * 4 { most = max(most, abs(Int(left[x]) - Int(right[x]))) }
        }
        return most
    }

    /// The box around every pixel that isn't exactly the same.
    static func difference(_ a: CVPixelBuffer, _ b: CVPixelBuffer) throws -> CGRect? {
        for buffer in [a, b] { CVPixelBufferLockBaseAddress(buffer, .readOnly) }
        defer { for buffer in [a, b] { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) } }
        let width = CVPixelBufferGetWidth(a), height = CVPixelBufferGetHeight(a)
        guard CVPixelBufferGetWidth(b) == width, CVPixelBufferGetHeight(b) == height else {
            return CGRect(x: 0, y: 0, width: width, height: height)
        }
        let first = try XCTUnwrap(CVPixelBufferGetBaseAddress(a)), second = try XCTUnwrap(CVPixelBufferGetBaseAddress(b))
        let strideA = CVPixelBufferGetBytesPerRow(a), strideB = CVPixelBufferGetBytesPerRow(b)
        return box(width: width, height: height) { UnsafeRawPointer(first + $0 * strideA) } _: { UnsafeRawPointer(second + $0 * strideB) }
    }

    static func difference(_ a: CGImage, _ b: CGImage) throws -> CGRect? {
        guard a.width == b.width, a.height == b.height else { return CGRect(x: 0, y: 0, width: a.width, height: a.height) }
        let bitmaps = [a, b].map { image -> CGContext in
            let context = SecretPage.context(image.width, image.height)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return context
        }
        let first = try XCTUnwrap(bitmaps[0].data), second = try XCTUnwrap(bitmaps[1].data), stride = a.width * 4
        return withExtendedLifetime(bitmaps) {
            box(width: a.width, height: a.height) { UnsafeRawPointer(first + $0 * stride) } _: { UnsafeRawPointer(second + $0 * stride) }
        }
    }

    private static func box(width: Int, height: Int, _ a: (Int) -> UnsafeRawPointer, _ b: (Int) -> UnsafeRawPointer) -> CGRect? {
        var left = Int.max, right = -1, top = -1, bottom = -1
        for y in 0..<height where memcmp(a(y), b(y), width * 4) != 0 {
            if top < 0 { top = y }
            bottom = y
            let first = a(y).assumingMemoryBound(to: UInt32.self), second = b(y).assumingMemoryBound(to: UInt32.self)
            var x = 0
            while first[x] == second[x] { x += 1 }
            left = min(left, x)
            x = width - 1
            while first[x] == second[x] { x -= 1 }
            right = max(right, x)
        }
        return top < 0 ? nil : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
}

extension VideoAnnotationSegment {
    /// A drawing with something opaque over each area, in points from its canvas's
    /// top left corner.
    static func covering(_ areas: [(CGRect, AnnotationTool)], canvasSize: CGSize, from start: Double, to end: Double) throws -> VideoAnnotationSegment {
        let boxes = areas.map { area, tool in
            let box = Annotation(tool: tool, startPoint: NSPoint(x: area.minX, y: canvasSize.height - area.maxY),
                                 endPoint: NSPoint(x: area.maxX, y: canvasSize.height - area.minY), color: .black, strokeWidth: 2)
            box.censorMode = .solid
            return box
        }
        return VideoAnnotationSegment(startTime: start, endTime: end, canvasSize: canvasSize,
                                      annotationData: try XCTUnwrap(AnnotationSerializer.encode(boxes)), entrance: .draw, exit: .fade)
    }

    /// A drawing with a loupe over an area that small, in the same points, and in
    /// its lens what the Annotate window puts there: the frame at `time`.
    @MainActor
    static func magnifying(_ area: CGRect, on document: VideoEditorDocument, at time: Double, from start: Double, to end: Double) async throws -> VideoAnnotationSegment {
        let size = canvasSize(forContent: document.contentSize)
        let loupe = Annotation(tool: .loupe, startPoint: NSPoint(x: 470, y: 10), endPoint: NSPoint(x: 630, y: 170), color: .black, strokeWidth: 160)
        loupe.loupeMagnification = 2
        loupe.loupeSourceRect = NSRect(x: area.midX - 40, y: size.height - area.midY - 40, width: 80, height: 80)
        loupe.sourceImage = NSImage(cgImage: try await VideoEditorExporter(document: document).recordingPicture(at: time), size: size)
        loupe.sourceImageBounds = NSRect(origin: .zero, size: size)
        loupe.bakedBlurNSImage = try XCTUnwrap(loupe.loupePicture(pixelsPerPoint: 1))
        return VideoAnnotationSegment(startTime: start, endTime: end, canvasSize: size, annotationData: try XCTUnwrap(data(for: [loupe])),
                                      entrance: .pop, exit: .fade, pictureTime: time)
    }
}

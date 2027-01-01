import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import XCTest

/// What Studio drew before the recording could sit off-center, gradients
/// could be made and clicks, shadows and borders could be adjusted: the code
/// of commit 788f3bc2. A project that uses none of that must not change by a
/// single pixel.
private enum Before {
    static func layout(contentSize: CGSize, crop rawCrop: CGRect, frame: VideoFrameStyle, scale: CGFloat,
                       maxDimension: CGFloat = 4096) -> (layout: VideoSceneLayout, canvas: CGSize) {
        let crop = VideoProjectLimits.normalizedRect(rawCrop)
        let cw = contentSize.width * crop.width, ch = contentSize.height * crop.height
        var canvas = CGSize(width: cw, height: ch)
        var video = CGRect(origin: .zero, size: canvas), radius: CGFloat = 0
        if frame.drawsBackground {
            let padding = CGFloat(frame.enabled ? frame.padding : 0)
            let margin = padding * min(cw, ch)
            var w = cw + 2 * margin, h = ch + 2 * margin
            if let ratio = frame.aspect.ratio {
                if w / h < ratio { w = h * ratio } else { h = w / ratio }
            }
            radius = frame.enabled ? CGFloat(frame.cornerRadius) * min(cw, ch) / 1080 : 0
            canvas = CGSize(width: w, height: h)
            video = CGRect(x: (w - cw) / 2, y: (h - ch) / 2, width: cw, height: ch)
        }
        let fit = min(1, maxDimension / max(canvas.width, canvas.height))
        let s = scale * fit
        let output = CGSize(width: max(2, (Int((canvas.width * s).rounded()) / 2) * 2),
                            height: max(2, (Int((canvas.height * s).rounded()) / 2) * 2))
        if frame.drawsBackground {
            let k = min(output.width / canvas.width, output.height / canvas.height)
            let vw = video.width * k, vh = video.height * k
            video = CGRect(x: (output.width - vw) / 2, y: (output.height - vh) / 2, width: vw, height: vh)
            radius *= k
        } else {
            video = CGRect(origin: .zero, size: output)
        }
        radius = min(radius, min(video.width, video.height) / 2)
        let layout = VideoSceneLayout(contentSize: contentSize, crop: crop, canvasSize: output, videoRect: video,
                                      cornerRadius: radius, drawsBackground: frame.drawsBackground)
        return (layout, CGSize(width: canvas.width * fit, height: canvas.height * fit))
    }

    @MainActor
    static func art(layout: VideoSceneLayout, frame: VideoFrameStyle) throws -> (background: CGImage, foreground: CGImage?) {
        let W = Int(layout.canvasSize.width), H = Int(layout.canvasSize.height)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        func context() throws -> CGContext {
            try XCTUnwrap(CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        }
        let ctx = try context()
        let bounds = CGRect(x: 0, y: 0, width: W, height: H)
        let short = CGFloat(min(W, H))
        if frame.background.kind == .color {
            let color = frame.background.color
            ctx.setFillColor(CGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1))
            ctx.fill(bounds)
        } else {
            var config = BeautifyConfig()
            config.styleIndex = VideoGradientCatalog.styleIndex(for: frame.background.gradientID)
            let mesh = BeautifyRenderer.prerenderBackground(config: config, width: W, height: H)
            BeautifyRenderer.drawGradientBackground(in: bounds, config: config, context: ctx, prerenderedMesh: mesh)
        }
        let video = CGRect(x: layout.videoRect.minX, y: CGFloat(H) - layout.videoRect.maxY,
                           width: layout.videoRect.width, height: layout.videoRect.height)
        let radius = layout.cornerRadius
        let path = CGPath(roundedRect: video, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if frame.enabled, frame.shadow > 0.001 {
            let unit = short / 1080
            let strength = CGFloat(frame.shadow)
            let ambient = 18 + 70 * strength
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -unit * (4 + 18 * strength)), blur: unit * ambient,
                          color: CGColor(gray: 0, alpha: 0.28 + 0.4 * strength))
            ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -unit * 3), blur: unit * (6 + 8 * strength),
                          color: CGColor(gray: 0, alpha: 0.18 + 0.2 * strength))
            ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath()
            ctx.restoreGState()
        }
        var foreground: CGImage?
        if frame.enabled, frame.border {
            let fg = try context()
            let width = max(1, short / 1080 * 1.5)
            let inset = video.insetBy(dx: width / 2, dy: width / 2)
            fg.addPath(CGPath(roundedRect: inset, cornerWidth: max(0, radius - width / 2),
                              cornerHeight: max(0, radius - width / 2), transform: nil))
            fg.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
            fg.setLineWidth(width)
            fg.strokePath()
            foreground = fg.makeImage()
        }
        return (try XCTUnwrap(ctx.makeImage()), foreground)
    }

    static func click(_ effect: VideoCursorStyle.ClickEffect, progress: Double, center: CGPoint, pointScale: CGFloat,
                      color: VideoRGBA, ripple: CIImage, ring: CIImage, on image: CIImage, canvas: CGSize) -> CIImage {
        func sprite(_ sprite: CIImage, diameter: CGFloat, opacity: CGFloat) -> CIImage {
            let k = diameter / sprite.extent.width
            let transform = CGAffineTransform(scaleX: k, y: k)
                .concatenating(CGAffineTransform(translationX: center.x - diameter / 2, y: center.y - diameter / 2))
            let a = CGFloat(color.a) * opacity
            return sprite.transformed(by: transform).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(color.r) * a, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: CGFloat(color.g) * a, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(color.b) * a, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: a),
            ]).composited(over: image)
        }
        let eased = 1 - pow(1 - progress, 3)
        switch effect {
        case .ripple:
            return sprite(ripple, diameter: (14 + 46 * CGFloat(eased)) * pointScale, opacity: CGFloat(pow(1 - progress, 1.6)) * 0.85)
        case .ring:
            return sprite(ring, diameter: (52 - 30 * CGFloat(eased)) * pointScale, opacity: CGFloat(sin(progress * .pi)) * 0.95)
        case .spotlight:
            let strength = CGFloat(sin(min(1, progress * 1.3) * .pi)) * 0.42
            guard strength > 0.005 else { return image }
            let gradient = CIFilter.radialGradient()
            gradient.center = center
            gradient.radius0 = Float(60 * pointScale)
            gradient.radius1 = Float(60 * pointScale * 1.9)
            gradient.color0 = CIColor(red: 0, green: 0, blue: 0, alpha: 0)
            gradient.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: strength)
            return gradient.outputImage!.cropped(to: CGRect(origin: .zero, size: canvas)).composited(over: image)
        default:
            return image
        }
    }
}

/// How a finished video looks: per-side padding, custom gradients, shadow and
/// border, click effects, pointer size and color correction.
@MainActor
final class VideoSceneLookTests: XCTestCase {
    private let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// The compositor's own working space: colors mix differently in others.
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])

    // MARK: Helpers

    /// RGBA pixels, top-left origin.
    private struct Picture: Equatable {
        let width: Int, height: Int
        let bytes: [UInt8]
        func rgba(_ x: Int, _ y: Int) -> [Int] {
            let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            return bytes[i..<i + 4].map(Int.init)
        }
        /// Largest difference of any channel of any pixel.
        func difference(from other: Picture) -> Int {
            guard width == other.width, height == other.height else { return .max }
            return zip(bytes, other.bytes).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
        }
    }

    private func picture(_ image: CIImage) -> Picture {
        let bounds = image.extent.integral
        let width = Int(bounds.width), height = Int(bounds.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        context.render(image, toBitmap: &bytes, rowBytes: width * 4, bounds: bounds, format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return Picture(width: width, height: height, bytes: bytes)
    }

    private func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ size: CGSize) -> CIImage {
        CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: CGRect(origin: .zero, size: size))
    }

    private func assertNear(_ a: [Int], _ b: [Int], _ tolerance: Int = 3, _ message: String = "",
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(zip(a.prefix(3), b.prefix(3)).allSatisfy { abs($0 - $1) <= tolerance },
                      "\(a) is not \(b). \(message)", file: file, line: line)
    }

    private func frame(_ change: (inout VideoFrameStyle) -> Void = { _ in }) -> VideoFrameStyle {
        var frame = VideoFrameStyle()
        frame.enabled = true
        frame.background.kind = .color
        frame.background.color = VideoRGBA(0, 1, 0)
        frame.shadow = 0
        frame.cornerRadius = 0
        change(&frame)
        return frame
    }

    private func layout(_ size: CGSize, _ frame: VideoFrameStyle, crop: CGRect? = nil, scale: CGFloat = 1) throws -> VideoSceneLayout {
        try XCTUnwrap(VideoSceneGeometry.layout(contentSize: size, crop: crop ?? full, frame: frame, scale: scale))
    }

    /// A take whose pointer goes to `point`, rests there and presses `button`
    /// at 1 s.
    private func recording(size: CGSize, point: CGPoint = CGPoint(x: 0.5, y: 0.5),
                           button: CursorTelemetry.Button = .left) -> CursorRecording {
        let header = CursorTelemetry.Header(sourcePointSize: size, pixelSize: size, frameRate: 30,
                                            cursorHiddenInVideo: true, overlaysInTelemetry: true)
        let x = Float(point.x), y = Float(point.y)
        return CursorRecording(header: header, events: [
            .start(time: 0), .move(time: 0, x: 0.1, y: 0.1), .move(time: 0.1, x: x, y: y),
            .button(time: 1, button: button, down: true, x: x, y: y),
            .button(time: 1.1, button: button, down: false, x: x, y: y), .move(time: 9, x: x, y: y),
        ])
    }

    /// The scene exactly as the editor builds it, on a solid recording.
    private func render(_ project: VideoProject, size: CGSize, content: CIImage? = nil, recording: CursorRecording? = nil,
                        at time: Double = 0, scale: CGFloat = 1, censors: [VideoCensorSnapshot] = []) throws -> CIImage {
        let layout = try layout(size, project.look.frame, crop: project.crop, scale: scale)
        let scene = VideoSceneBuilder.snapshot(
            project: project, layout: layout, recording: recording,
            track: recording.map { CursorMotion.buildTrack(from: $0, smoothing: 0) },
            assets: VideoSceneBuilder.makeAssets(recording: recording), art: VideoSceneArtCache(), directory: nil,
            drawsCursor: recording != nil, rendersOverlays: false, suspendCamera: false, webcam: nil)
        return VideoSceneRenderer.render(content: content ?? solid(1, 0, 0, size), time: time, scene: scene,
                                         censors: censors, texts: [])
    }

    private func project(_ frame: VideoFrameStyle? = nil, _ change: (VideoProject) -> Void = { _ in }) -> VideoProject {
        var look = VideoLook()
        if let frame { look.frame = frame }
        look.cursor.motionBlur = 0
        // The system arrow has no image without a window server.
        look.cursor.appearance = .dot
        look.zoom.motionBlur = 0
        let project = VideoProject(sourceDuration: 10, look: look)
        change(project)
        return project
    }

    /// A project whose resting pointer is hidden when the button goes down.
    private func idle(_ change: (inout VideoCursorStyle) -> Void) -> VideoProject {
        project { $0.look.cursor.hideWhenIdle = true; $0.look.cursor.idleDelay = 0.5; change(&$0.look.cursor) }
    }

    // MARK: Nothing turned on, nothing changed

    func testLayoutsWithoutSidesAreExactlyWhatTheyWere() throws {
        for size in [CGSize(width: 1920, height: 1080), CGSize(width: 1133, height: 777), CGSize(width: 5120, height: 2880), CGSize(width: 401, height: 899)] {
            for crop in [full, CGRect(x: 0.1, y: 0.2, width: 0.37, height: 0.71)] {
                for aspect in VideoAspectRatio.allCases {
                    for (enabled, padding) in [(false, 0.08), (true, 0), (true, 0.08), (true, 0.35)] {
                        var frame = VideoFrameStyle()
                        frame.enabled = enabled
                        frame.padding = padding
                        frame.aspect = aspect
                        for scale in [1, 0.5, 0.37] as [CGFloat] {
                            let before = Before.layout(contentSize: size, crop: crop, frame: frame, scale: scale)
                            XCTAssertEqual(VideoSceneGeometry.layout(contentSize: size, crop: crop, frame: frame, scale: scale),
                                           before.layout, "\(size) \(crop) \(aspect) \(enabled) \(padding) at \(scale)")
                            XCTAssertEqual(VideoSceneGeometry.nativeCanvasSize(contentSize: size, crop: crop, frame: frame), before.canvas)
                        }
                    }
                }
            }
        }
    }

    func testFrameArtIsExactlyWhatItWas() throws {
        let size = CGSize(width: 640, height: 400)
        var frames: [VideoFrameStyle] = []
        for shadow in [0, 0.6, 1] {
            for border in [false, true] {
                var frame = VideoFrameStyle()
                frame.enabled = true
                frame.shadow = shadow
                frame.border = border
                frame.background.gradientID = "linear-3"
                frames.append(frame)
                frame.background.kind = .color
                frame.cornerRadius = 40
                frames.append(frame)
            }
        }
        // Old project files decode to the same styles.
        let old = #"{"enabled":true,"padding":0.1,"cornerRadius":20,"shadow":0.8,"border":true,"background":{"kind":"gradient","gradientID":"linear-5"}}"#
        frames.append(try JSONDecoder().decode(VideoFrameStyle.self, from: Data(old.utf8)))
        for frame in frames {
            let layout = try layout(size, frame, scale: 0.9)
            let now = VideoSceneArtCache().art(layout: layout, frame: frame, directory: nil)
            let before = try Before.art(layout: layout, frame: frame)
            XCTAssertEqual(picture(try XCTUnwrap(now.background)).difference(from: picture(CIImage(cgImage: before.background))), 0)
            XCTAssertEqual(now.foreground == nil, before.foreground == nil)
            if let a = now.foreground, let b = before.foreground {
                XCTAssertEqual(picture(a).difference(from: picture(CIImage(cgImage: b))), 0, "the border")
            }
        }
    }

    func testClickEffectsAreExactlyWhatTheyWere() throws {
        let size = CGSize(width: 320, height: 200)
        let assets = VideoSceneBuilder.makeAssets(recording: nil)
        let plain = solid(1, 0, 0, size)
        for effect in [VideoCursorStyle.ClickEffect.ripple, .ring, .spotlight] {
            for (color, button) in [(VideoRGBA.clickDefault, CursorTelemetry.Button.left), (VideoRGBA(0.1, 0.5, 1, 0.8), .right)] {
                // The idle pointer is hidden by then, so only the effect shows.
                let project = idle { $0.clickEffect = effect; $0.clickColor = color; $0.size = 2 }
                for progress in [0.05, 0.3, 0.7, 0.95] {
                    let now = picture(try render(project, size: size, recording: recording(size: size, button: button), at: 1 + progress * 0.5))
                    let before = picture(Before.click(effect, progress: progress, center: CGPoint(x: 160, y: 100), pointScale: 2, color: color,
                                                      ripple: try XCTUnwrap(assets.ripple), ring: try XCTUnwrap(assets.ringPulse),
                                                      on: plain, canvas: size))
                    XCTAssertEqual(now.difference(from: before), 0, "\(effect) at \(progress)")
                    if progress == 0.3 { XCTAssertGreaterThan(now.difference(from: picture(plain)), 20, "\(effect) shows") }
                }
                let over = picture(try render(project, size: size, recording: recording(size: size, button: button), at: 1.5))
                XCTAssertEqual(over.difference(from: picture(plain)), 0, "half a second, as before")
            }
        }
    }

    func testAProjectFromBeforeTheseSettingsTurnsNothingOn() throws {
        let json = #"""
        {"version":1,"sourceDuration":20,"trimStart":0,"trimEnd":20,
         "look":{"frame":{"enabled":true,"padding":0.1},"cursor":{"clickEffect":"ring","size":2}}}
        """#
        let project = try XCTUnwrap(VideoProject.decode(Data(json.utf8)))
        XCTAssertNil(project.look.frame.paddingSides)
        XCTAssertNil(project.look.frame.background.customGradient)
        XCTAssertEqual(project.look.frame.shadowSize, 1)
        XCTAssertEqual(project.look.frame.borderWidth, 1.5)
        XCTAssertEqual(project.look.frame.borderColor, VideoRGBA(1, 1, 1, 0.22))
        XCTAssertEqual(project.look.cursor.clickEffect, .ring)
        XCTAssertEqual(project.look.cursor.clickSize, 1)
        XCTAssertEqual(project.look.cursor.clickOpacity, 1)
        XCTAssertEqual(project.look.cursor.clickDuration, CursorClickEffect.duration)
        XCTAssertNil(project.look.cursor.rightClickColor)
        XCTAssertFalse(project.look.cursor.keepsSizeWhenZooming)
        XCTAssertTrue(project.color.isNeutral)
        XCTAssertFalse(project.placedZoomsOnOpen)
        XCTAssertNil(project.lookPresetID)
    }

    // MARK: Padding per side

    func testFourEqualSidesAreTheLinkedPadding() throws {
        for size in [CGSize(width: 1920, height: 1080), CGSize(width: 1133, height: 777)] {
            for aspect in VideoAspectRatio.allCases {
                let linked = frame { $0.padding = 0.12; $0.aspect = aspect; $0.cornerRadius = 20 }
                var sided = linked
                sided.paddingSides = VideoFramePadding(all: 0.12)
                let a = try layout(size, linked, scale: 0.6), b = try layout(size, sided, scale: 0.6)
                XCTAssertEqual(a.canvasSize, b.canvasSize)
                XCTAssertEqual(a.cornerRadius, b.cornerRadius, accuracy: 0.0001)
                for (x, y) in [(a.videoRect.minX, b.videoRect.minX), (a.videoRect.minY, b.videoRect.minY),
                               (a.videoRect.maxX, b.videoRect.maxX), (a.videoRect.maxY, b.videoRect.maxY)] {
                    XCTAssertEqual(x, y, accuracy: 0.0001, "\(size) \(aspect)")
                }
            }
        }
    }

    func testEachSideGetsItsOwnSpace() throws {
        let sided = frame { $0.paddingSides = VideoFramePadding(top: 0.1, left: 0.4, bottom: 0.2, right: 0.05) }
        let layout = try layout(CGSize(width: 1600, height: 1000), sided)
        // Fractions of the shorter side, 1000 pixels.
        XCTAssertEqual(layout.canvasSize, CGSize(width: 2050, height: 1300))
        XCTAssertEqual(layout.videoRect.minX, 400, accuracy: 0.01)
        XCTAssertEqual(layout.videoRect.minY, 100, accuracy: 0.01)
        XCTAssertEqual(layout.videoRect.maxX, 2000, accuracy: 0.01)
        XCTAssertEqual(layout.videoRect.maxY, 1100, accuracy: 0.01)
        let image = picture(try render(project(sided), size: CGSize(width: 1600, height: 1000)))
        assertNear(image.rgba(395, 600), [0, 255, 0]); assertNear(image.rgba(405, 600), [255, 0, 0])
        assertNear(image.rgba(1995, 600), [255, 0, 0]); assertNear(image.rgba(2005, 600), [0, 255, 0])
        assertNear(image.rgba(1000, 95), [0, 255, 0]); assertNear(image.rgba(1000, 105), [255, 0, 0])
        assertNear(image.rgba(1000, 1095), [255, 0, 0]); assertNear(image.rgba(1000, 1105), [0, 255, 0])
        // The sides belong to the frame, like the padding does.
        var off = sided
        off.enabled = false
        XCTAssertEqual(try self.layout(CGSize(width: 1600, height: 1000), off).canvasSize, CGSize(width: 1600, height: 1000))
    }

    /// The product-page look: off to one side and out of the picture.
    func testTheRecordingRunsOffAnEdge() throws {
        let size = CGSize(width: 800, height: 500)
        // Four vertical bands; the last fifth of the recording is cut off.
        let bands = [(1.0, 0.0, 0.0), (0.0, 0.0, 1.0), (1.0, 1.0, 1.0), (0.0, 0.0, 0.0), (1.0, 1.0, 0.0)].enumerated()
            .reduce(solid(0, 0, 0, size)) { image, band in
                solid(band.element.0, band.element.1, band.element.2, CGSize(width: 160, height: 500))
                    .transformed(by: CGAffineTransform(translationX: CGFloat(band.offset) * 160, y: 0)).composited(over: image)
            }
        let sided = frame { $0.paddingSides = VideoFramePadding(top: 0.1, left: 0.1, bottom: 0.1, right: -0.32); $0.cornerRadius = 30 }
        let layout = try layout(size, sided)
        XCTAssertEqual(layout.canvasSize, CGSize(width: 690, height: 600))
        XCTAssertEqual(layout.videoRect.maxX, 850, accuracy: 0.01, "160 pixels past the edge")
        let image = picture(try render(project(sided), size: size, content: bands))
        XCTAssertEqual(image.width, 690)
        assertNear(image.rgba(60, 300), [255, 0, 0])
        assertNear(image.rgba(689, 300), [0, 0, 0], 3, "the fourth band ends at the edge")
        assertNear(image.rgba(520, 300), [255, 255, 255])
        // Square where it leaves the picture, round on the side that shows.
        assertNear(image.rgba(689, 52), [0, 0, 0])
        assertNear(image.rgba(51, 51), [0, 255, 0])
    }

    func testATouchedEdgeNeverShowsBackground() throws {
        // Even pixel sizes round the canvas; that pixel must not become a
        // line of background along the edge the recording sits on.
        for width in stride(from: 601, through: 645, by: 4) {
            let size = CGSize(width: CGFloat(width), height: 401)
            for scale in [1, 0.43] as [CGFloat] {
                let sided = frame { $0.paddingSides = VideoFramePadding(top: 0.1, left: 0.15, bottom: 0, right: 0) }
                let image = picture(try render(project(sided), size: size, scale: scale))
                for y in [image.height / 2, image.height - 1] {
                    assertNear(image.rgba(image.width - 1, y), [255, 0, 0], 3, "\(width) at \(scale)")
                }
                assertNear(image.rgba(image.width / 2, image.height - 1), [255, 0, 0], 3, "\(width) at \(scale)")
                // Both sides of one axis touched: nothing to give the pixel to.
                let flush = frame { $0.paddingSides = VideoFramePadding(top: 0.1, left: 0, bottom: 0.1, right: 0) }
                let filled = picture(try render(project(flush), size: size, scale: scale))
                assertNear(filled.rgba(0, filled.height / 2), [255, 0, 0], 3, "\(width) at \(scale)")
                assertNear(filled.rgba(filled.width - 1, filled.height / 2), [255, 0, 0], 3, "\(width) at \(scale)")
            }
        }
    }

    func testAFixedAspectAddsSpaceOnlyWhereThereIsSome() throws {
        let size = CGSize(width: 1000, height: 1000)
        // Runs off the right edge; the space 16:9 needs all goes left.
        let sided = frame { $0.paddingSides = VideoFramePadding(top: 0.1, left: 0.1, bottom: 0.1, right: -0.2); $0.aspect = .wide16x9 }
        let layout = try layout(size, sided)
        XCTAssertEqual(layout.canvasSize.width / layout.canvasSize.height, 16.0 / 9, accuracy: 0.003)
        XCTAssertEqual(layout.videoRect.maxX - layout.canvasSize.width, 200, accuracy: 0.5)
        XCTAssertEqual(layout.videoRect.minY, 100, accuracy: 0.5)
        // Both sides have some: in proportion to what they have.
        let shared = frame { $0.paddingSides = VideoFramePadding(top: 0.1, left: 0.3, bottom: 0.1, right: 0.1); $0.aspect = .wide16x9 }
        let wide = try self.layout(size, shared)
        XCTAssertEqual(wide.videoRect.minX / (wide.canvasSize.width - wide.videoRect.maxX), 3, accuracy: 0.01)
    }

    func testNewItemsStartWhereTheRecordingShows() throws {
        let size = CGSize(width: 1600, height: 1000), media = CGSize(width: 800, height: 200)
        let usual: [(String, (CGSize) -> CGRect)] = [
            ("text", { _ in VideoTextSegment(startTime: 0, endTime: 3).rect }),
            ("blur", { _ in VideoCensorSegment(startTime: 0, endTime: 3, style: .blur).rect }),
            ("picture", { VideoOverlaySegment.defaultRect(mediaSize: media, contentSize: $0) }),
        ]
        // Nothing hides them: the usual place, over the background too.
        let inside = frame { $0.paddingSides = VideoFramePadding(top: 0.3, left: 0.1, bottom: 0, right: 0.2) }
        for (name, rect) in usual {
            XCTAssertEqual(try layout(size, VideoFrameStyle()).startingRect(rect), rect(size), name)
            XCTAssertEqual(try layout(size, inside).startingRect(rect), rect(size), name)
            XCTAssertEqual(try layout(size, frame(), crop: CGRect(x: 0.04, y: 0.05, width: 0.92, height: 0.85)).startingRect(rect), rect(size), name)
        }
        // Off the bottom and the right, and a crop that leaves the middle out.
        let off = frame { $0.paddingSides = VideoFramePadding(top: 0.1, left: 0.1, bottom: -0.4, right: -0.4) }
        for (name, rect) in usual {
            for crop in [full, CGRect(x: 0, y: 0, width: 0.4, height: 1), CGRect(x: 0.5, y: 0.6, width: 0.5, height: 0.4)] {
                let layout = try layout(size, off, crop: crop)
                let placed = layout.startingRect(rect), shown = layout.canvasRect(forContent: placed)
                XCTAssertTrue(CGRect(origin: .zero, size: layout.canvasSize).contains(shown), "\(name) \(crop) \(shown)")
                XCTAssertTrue(layout.videoRect.contains(shown), "\(name) \(crop) \(shown)")
                if name == "picture" { XCTAssertEqual(shown.width / shown.height, 4, accuracy: 0.01, "keeps its shape") }
            }
        }
    }

    /// Whatever is placed on the recording stays on it: texts and pointer go
    /// through the same layout, here with a crop and a zoom on top.
    func testContentStaysPutWithSidesCropAndZoom() throws {
        let size = CGSize(width: 800, height: 600)
        let spot = CGPoint(x: 0.6, y: 0.55)
        // A blue mark in the recording at `spot`.
        let mark = solid(0, 0, 1, CGSize(width: 40, height: 40))
            .transformed(by: CGAffineTransform(translationX: spot.x * 800 - 20, y: (1 - spot.y) * 600 - 20))
        let content = mark.composited(over: solid(1, 0, 0, size))
        let project = project(frame { $0.paddingSides = VideoFramePadding(top: 0.3, left: 0.5, bottom: -0.1, right: 0) }) {
            $0.crop = CGRect(x: 0.2, y: 0.1, width: 0.7, height: 0.8)
            $0.look.cursor.appearance = .dot
            $0.look.cursor.clickEffect = .none
            $0.look.cursor.size = 0.5
            let zoom = VideoZoomSegment(startTime: 0, endTime: 8, zoomLevel: 2.2, center: spot)
            zoom.fadeIn = 0.1
            zoom.fadeOut = 0.1
            $0.zooms = [zoom]
        }
        for scale in [1, 0.5] as [CGFloat] {
            let layout = try layout(size, project.look.frame, crop: project.crop, scale: scale)
            let scene = VideoSceneBuilder.snapshot(project: project, layout: layout, recording: nil, track: nil,
                assets: VideoSceneBuilder.makeAssets(recording: nil), art: VideoSceneArtCache(), directory: nil,
                drawsCursor: false, rendersOverlays: false, suspendCamera: false, webcam: nil)
            let camera = scene.camera.state(at: 4)
            XCTAssertEqual(camera.zoom, 2.2, accuracy: 0.01)
            let center = VideoSceneRenderer.outputPoint(spot, layout: layout, camera: camera)
            let plain = picture(try render(project, size: size, content: content, at: 4, scale: scale))
            let reach = 20 * layout.contentScale * camera.zoom
            for (dx, dy) in [(-0.9, 0.0), (0.9, 0.0), (0.0, -0.9), (0.0, 0.9)] {
                assertNear(plain.rgba(Int(center.x + dx * reach), Int(center.y + dy * reach)), [0, 0, 255])
                assertNear(plain.rgba(Int(center.x + dx * reach * 1.3), Int(center.y + dy * reach * 1.3)), [255, 0, 0])
            }
            // The pointer, recorded there, lands in the middle of the mark.
            let pointed = picture(try render(project, size: size, content: content,
                                             recording: recording(size: size, point: spot), at: 4, scale: scale))
            assertNear(pointed.rgba(Int(center.x), Int(center.y)), [20, 20, 20], 30, "the dot pointer")
        }
    }

    func testExportSizesFollowTheSides() throws {
        let sided = frame { $0.paddingSides = VideoFramePadding(top: 0, left: 0.25, bottom: 0, right: -0.1) }
        let native = try XCTUnwrap(VideoSceneGeometry.nativeCanvasSize(contentSize: CGSize(width: 1920, height: 1080), crop: full, frame: sided))
        XCTAssertEqual(native.width, 1920 + 0.15 * 1080, accuracy: 0.01)
        XCTAssertEqual(native.height, 1080, accuracy: 0.01)
        let layout = try layout(CGSize(width: 1920, height: 1080), sided, scale: 1280 / native.width)
        XCTAssertEqual(layout.canvasSize.width, 1280, "a chosen width comes out exactly")
    }

    func testDamagedSidesAreRepaired() throws {
        let json = #"{"enabled":true,"paddingSides":{"top":9,"left":"wide","bottom":-7},"shadowSize":-1,"borderWidth":900,"borderColor":3}"#
        let frame = try JSONDecoder().decode(VideoFrameStyle.self, from: Data(json.utf8))
        XCTAssertEqual(frame.paddingSides, VideoFramePadding(top: 0.6, left: 0.08, bottom: -0.4, right: 0.08))
        XCTAssertEqual(frame.shadowSize, 0.2)
        XCTAssertEqual(frame.borderWidth, 16)
        XCTAssertEqual(frame.borderColor, VideoFrameStyle.standardBorderColor)
        // The extremes still make a picture.
        for value in [-0.4, 0.6] {
            let sided = self.frame { $0.paddingSides = VideoFramePadding(all: value) }
            XCTAssertGreaterThan(try layout(CGSize(width: 400, height: 400), sided).canvasSize.width, 70)
        }
    }

    // MARK: Shadow and border

    func testShadowSizeReachesFurther() throws {
        let size = CGSize(width: 600, height: 400)
        func darkness(_ shadowSize: Double, _ distance: Int) throws -> Int {
            let frame = frame { $0.padding = 0.35; $0.shadow = 1; $0.shadowSize = shadowSize; $0.background.color = .white }
            let layout = try layout(size, frame)
            return 255 - picture(try render(project(frame), size: size)).rgba(Int(layout.videoRect.midX), Int(layout.videoRect.maxY) + distance)[0]
        }
        XCTAssertGreaterThan(try darkness(2.5, 60), try darkness(1, 60) + 10)
        XCTAssertLessThan(try darkness(0.2, 30), try darkness(1, 30) - 10)
    }

    func testBorderTakesItsWidthAndColor() throws {
        let size = CGSize(width: 1080, height: 1080)
        let frame = frame { $0.border = true; $0.borderWidth = 10; $0.borderColor = VideoRGBA(0, 0, 1); $0.padding = 0.1 }
        let layout = try layout(size, frame)
        let image = picture(try render(project(frame), size: size))
        // Inside the recording's edge, 10 points at a 1080-pixel canvas.
        let edge = Int(layout.videoRect.minX), y = Int(layout.videoRect.midY)
        let width = 10 * layout.canvasSize.height / 1080
        assertNear(image.rgba(edge - 2, y), [0, 255, 0])
        assertNear(image.rgba(edge + 2, y), [0, 0, 255])
        assertNear(image.rgba(edge + Int(width) - 2, y), [0, 0, 255])
        assertNear(image.rgba(edge + Int(width) + 2, y), [255, 0, 0])
    }

    // MARK: Custom gradient

    func testLinearGradientRunsAlongItsAngle() throws {
        let red = VideoRGBA(1, 0, 0), blue = VideoRGBA(0, 0, 1)
        // Angle → where the first and the last color sit, top-left origin.
        for (angle, first, last) in [(0.0, (100, 99), (100, 0)), (90, (0, 50), (199, 50)), (180, (100, 0), (100, 99)),
                                     (270, (199, 50), (0, 50)), (135, (0, 0), (199, 99)), (45, (0, 99), (199, 0))] {
            let gradient = VideoCustomGradient(angle: angle, stops: [.init(red, at: 0), .init(blue, at: 1)])
            for flipped in [false, true] {
                let image = try draw(gradient, CGSize(width: 200, height: 100), flipped: flipped)
                assertNear(image.rgba(first.0, first.1), [255, 0, 0], 6, "\(angle) starts, flipped \(flipped)")
                assertNear(image.rgba(last.0, last.1), [0, 0, 255], 6, "\(angle) ends, flipped \(flipped)")
                assertNear(image.rgba(100, 50), [128, 0, 128], 4, "\(angle) in the middle")
            }
        }
    }

    func testRadialGradientSpreadsFromTheCenter() throws {
        let gradient = VideoCustomGradient(kind: .radial, stops: [.init(.white, at: 0), .init(VideoRGBA(1, 0, 0), at: 0.5), .init(.black, at: 1)])
        let image = try draw(gradient, CGSize(width: 300, height: 200))
        assertNear(image.rgba(150, 100), [255, 255, 255], 6)
        for (x, y) in [(0, 0), (299, 0), (0, 199), (299, 199)] { assertNear(image.rgba(x, y), [0, 0, 0], 6) }
        // Half way to the corner: 90 points from the center in any direction.
        assertNear(image.rgba(240, 100), [255, 0, 0], 8)
        assertNear(image.rgba(150, 190), [255, 0, 0], 8)
    }

    func testTheCanvasShowsWhatTheSwatchShowsAtEveryScale() throws {
        let gradient = VideoCustomGradient(kind: .linear, angle: 60,
                                           stops: [.init(VideoRGBA(0.9, 0.2, 0.3), at: 0.1), .init(VideoRGBA(0.2, 0.8, 0.4), at: 0.5),
                                                   .init(VideoRGBA(0.1, 0.1, 0.9), at: 0.8)])
        let frame = frame { $0.background.kind = .gradient; $0.background.gradientID = VideoCustomGradient.id
            $0.background.customGradient = gradient; $0.padding = 0.3 }
        for scale in [1, 0.4] as [CGFloat] {
            let layout = try layout(CGSize(width: 900, height: 500), frame, scale: scale)
            let canvas = picture(try XCTUnwrap(VideoSceneArtCache().art(layout: layout, frame: frame, directory: nil).background))
            let swatch = try draw(gradient, layout.canvasSize, flipped: true)
            XCTAssertLessThanOrEqual(canvas.difference(from: swatch), 2, "at \(scale)")
        }
        // Selected but missing (a damaged file): a built-in gradient, not nothing.
        var broken = frame
        broken.background.customGradient = nil
        let layout = try layout(CGSize(width: 300, height: 200), broken)
        let image = picture(try XCTUnwrap(VideoSceneArtCache().art(layout: layout, frame: broken, directory: nil).background))
        XCTAssertEqual(image.rgba(5, 5)[3], 255)
    }

    /// Turning "Custom gradient" on starts from the built-in one picked before it.
    func testACustomGradientStartsLikeTheBuiltInOne() throws {
        var compared = 0
        for (index, style) in BeautifyRenderer.styles.enumerated() {
            let id = VideoGradientCatalog.id(forStyleIndex: index)
            // Mesh gradients have no direction to start from, only colors, and
            // the one with five colors loses one.
            guard id.hasPrefix("linear"), style.stops.count <= VideoCustomGradient.stopCount.upperBound else { continue }
            var frame = frame { $0.background.kind = .gradient; $0.background.gradientID = id; $0.shadow = 0; $0.padding = 0.3 }
            let layout = try layout(CGSize(width: 320, height: 180), frame)
            let builtIn = picture(try XCTUnwrap(VideoSceneArtCache().art(layout: layout, frame: frame, directory: nil).background))
            frame.background.gradientID = VideoCustomGradient.id
            frame.background.customGradient = VideoCustomGradient(like: style)
            let own = picture(try XCTUnwrap(VideoSceneArtCache().art(layout: layout, frame: frame, directory: nil).background))
            XCTAssertLessThan(own.difference(from: builtIn), 12, id)
            compared += 1
        }
        XCTAssertGreaterThan(compared, 25)
    }

    private func draw(_ gradient: VideoCustomGradient, _ size: CGSize, flipped: Bool = false) throws -> Picture {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if flipped {
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }
        gradient.draw(in: CGRect(origin: .zero, size: size), context: context, flipped: flipped)
        return picture(CIImage(cgImage: try XCTUnwrap(context.makeImage())))
    }

    func testGradientStopsStayUsable() throws {
        var gradient = VideoCustomGradient(stops: [.init(.black, at: 0.2), .init(.white, at: 0.8)])
        XCTAssertFalse(gradient.canRemoveStop)
        gradient.removeStop(at: 0)
        XCTAssertEqual(gradient.stops.count, 2, "two stops are the least")
        // A new stop takes the color already there, so nothing jumps.
        XCTAssertEqual(gradient.roomiestLocation, 0.5, accuracy: 0.001)
        XCTAssertEqual(gradient.addStop(at: 0.5), 1)
        XCTAssertEqual(gradient.stops[1].color.r, 0.5, accuracy: 0.001)
        XCTAssertEqual(gradient.addStop(at: 0.9), 3)
        XCTAssertEqual(gradient.stops[3].color, .white)
        XCTAssertNil(gradient.addStop(at: 0.1), "four are the most")
        // A dragged stop pushes against its neighbours instead of swapping.
        gradient.moveStop(at: 1, to: 2)
        XCTAssertEqual(gradient.stops.map(\.location), [0.2, 0.8, 0.8, 0.9])
        gradient.moveStop(at: 0, to: -3)
        XCTAssertEqual(gradient.stops[0].location, 0)
        gradient.removeStop(at: 1)
        XCTAssertEqual(gradient.stops.map(\.location), [0, 0.8, 0.9])
    }

    func testDamagedGradientsAreRepaired() throws {
        func decode(_ json: String) throws -> VideoCustomGradient { try JSONDecoder().decode(VideoCustomGradient.self, from: Data(json.utf8)) }
        let repaired = try decode(#"{"kind":"conic","angle":-90,"stops":[{"color":{"r":1,"g":0,"b":0},"location":0.9},7,{"location":0.5},{"color":{"r":0,"g":0,"b":1},"location":-4}]}"#)
        XCTAssertEqual(repaired.kind, .linear)
        XCTAssertEqual(repaired.angle, 270)
        XCTAssertEqual(repaired.stops.map(\.location), [0, 0.9], "sorted, unreadable stops dropped")
        XCTAssertEqual(try decode(#"{"stops":[]}"#).stops, VideoCustomGradient.standardStops)
        XCTAssertEqual(try decode(#"{"stops":"none"}"#).stops, VideoCustomGradient.standardStops)
        let many = (0..<9).map { #"{"color":{"r":0,"g":0,"b":0},"location":0.\#($0)}"# }.joined(separator: ",")
        XCTAssertEqual(try decode("{\"stops\":[\(many)]}").stops.count, 4)
    }

    // MARK: Clicks and pointer

    /// The frame `progress` of the way through the click effect, on mid gray.
    private func click(_ project: VideoProject, button: CursorTelemetry.Button = .left, at progress: Double) throws -> Picture {
        let size = CGSize(width: 300, height: 200)
        return picture(try render(project, size: size, content: solid(0.5, 0.5, 0.5, size), recording: recording(size: size, button: button),
                                  at: 1 + progress * project.look.cursor.clickDuration))
    }

    /// The color `distance` to the left of the click and half as far above it.
    private func clickColor(_ project: VideoProject, button: CursorTelemetry.Button = .left, at progress: Double,
                            distance: CGFloat = 14) throws -> [Int] {
        try click(project, button: button, at: progress).rgba(Int(150 - distance), Int(100 - distance / 2))
    }

    private func pulse(_ change: (inout VideoCursorStyle) -> Void = { _ in }) -> VideoProject {
        idle { $0.clickEffect = .pulse; $0.clickColor = VideoRGBA(0.1, 0.4, 0.9); $0.size = 1; change(&$0) }
    }

    func testRightClicksTakeTheirOwnColor() throws {
        /// The pixel the effect changed most, wherever a thin ring happens to be.
        func strongest(_ project: VideoProject, _ button: CursorTelemetry.Button) throws -> [Int] {
            let image = try click(project, button: button, at: 0.3)
            return (0..<image.height).flatMap { y in (0..<image.width).map { image.rgba($0, y) } }
                .max { a, b in a.prefix(3).map { abs($0 - 128) }.max()! < b.prefix(3).map { abs($0 - 128) }.max()! }!
        }
        for effect in [VideoCursorStyle.ClickEffect.pulse, .ripple, .ring] {
            let project = pulse { $0.clickEffect = effect; $0.clickColor = VideoRGBA(0, 0, 1); $0.size = 2; $0.clickSize = 1.5 }
            let same = try strongest(project, .right)
            XCTAssertEqual(same, try strongest(project, .left), "like left clicks until it is set")
            project.look.cursor.rightClickColor = VideoRGBA(1, 0, 0)
            let left = try strongest(project, .left), right = try strongest(project, .right)
            XCTAssertEqual(left, same)
            XCTAssertGreaterThan(left[2], left[0], "\(effect) blue")
            XCTAssertGreaterThan(right[0], right[2], "\(effect) red")
        }
    }

    func testPulseShowsThePickedColorAndFades() throws {
        // Right after the press, close to the click: mostly the color itself.
        let fresh = try clickColor(pulse(), at: 0.02, distance: 4)
        XCTAssertLessThan(fresh[0], 90)
        XCTAssertGreaterThan(fresh[2], 200)
        let later = try clickColor(pulse(), at: 0.6), gone = try clickColor(pulse(), at: 1.01)
        assertNear(gone, [128, 128, 128], 1)
        XCTAssertGreaterThan(later[2], 130)
        XCTAssertLessThan(later[2], fresh[2])
    }

    func testClickSizeStrengthAndDuration() throws {
        // Bigger: reaches a spot the standard one does not.
        assertNear(try clickColor(pulse(), at: 0.3, distance: 40), [128, 128, 128], 1)
        XCTAssertGreaterThan(try clickColor(pulse { $0.clickSize = 2.5 }, at: 0.3, distance: 40)[2], 150)
        let faint = try clickColor(pulse { $0.clickOpacity = 0.3 }, at: 0.2), strong = try clickColor(pulse(), at: 0.2)
        XCTAssertGreaterThan(strong[2] - 128, (faint[2] - 128) * 2)
        XCTAssertGreaterThan(faint[2], 135)
        // Longer: still there when the standard one is over.
        let size = CGSize(width: 300, height: 200)
        func shown(_ duration: Double) throws -> Int {
            let image = try render(pulse { $0.clickDuration = duration }, size: size, content: solid(0.5, 0.5, 0.5, size),
                                   recording: recording(size: size), at: 1.8)
            return picture(image).rgba(140, 95)[2]
        }
        XCTAssertEqual(Double(try shown(0.5)), 127.5, accuracy: 0.6, "over")
        XCTAssertGreaterThan(try shown(1.5), 145)
    }

    func testPointerCanKeepItsSizeWhileZooming() throws {
        let size = CGSize(width: 400, height: 300)
        /// Width in pixels of the (dark-centered, white-ringed) dot pointer.
        func pointerWidth(keeps: Bool, zoom: Double?) throws -> Int {
            let project = project {
                $0.look.cursor.appearance = .dot
                $0.look.cursor.clickEffect = .none
                $0.look.cursor.size = 1
                $0.look.cursor.keepsSizeWhenZooming = keeps
                if let zoom { $0.zooms = [VideoZoomSegment(startTime: 2, endTime: 8, zoomLevel: zoom, center: CGPoint(x: 0.5, y: 0.5))] }
            }
            let image = picture(try render(project, size: size, content: solid(1, 0, 0, size), recording: recording(size: size), at: 5))
            return (0..<image.width).filter { image.rgba($0, 150)[2] > 128 || image.rgba($0, 150)[0] < 60 }.count
        }
        let plain = try pointerWidth(keeps: false, zoom: nil)
        XCTAssertGreaterThan(plain, 8)
        XCTAssertEqual(try pointerWidth(keeps: true, zoom: nil), plain, "no zoom, no difference")
        XCTAssertEqual(Double(try pointerWidth(keeps: false, zoom: 2.5)), Double(plain) * 2.5, accuracy: 3)
        XCTAssertEqual(Double(try pointerWidth(keeps: true, zoom: 2.5)), Double(plain), accuracy: 1)
    }

    // MARK: Color

    func testNeutralColorLeavesTheRecordingAlone() {
        let content = solid(0.3, 0.5, 0.7, CGSize(width: 20, height: 20))
        XCTAssertTrue(VideoColorAdjustment().apply(to: content) === content, "nothing is filtered")
        XCTAssertTrue(VideoColorAdjustment(brightness: .nan, contrast: .infinity).isNeutral)
    }

    func testColorChangesTheRecordingOnly() throws {
        let size = CGSize(width: 200, height: 200)
        func corrected(_ color: VideoColorAdjustment, _ rgb: [CGFloat]) throws -> (recording: [Int], background: [Int], censor: [Int]) {
            let project = project(frame { $0.padding = 0.2; $0.background.color = VideoRGBA(0.3, 0.5, 0.7) }) { $0.color = color }
            let censor = VideoCensorSegment(startTime: 0, endTime: 5, rect: CGRect(x: 0, y: 0, width: 0.3, height: 0.3), style: .solid)
            let image = picture(try render(project, size: size, content: solid(rgb[0], rgb[1], rgb[2], size), at: 1, censors: [VideoCensorSnapshot(censor)]))
            return (image.rgba(140, 140), image.rgba(5, 5), image.rgba(60, 60))
        }
        let color: [CGFloat] = [0.6, 0.4, 0.2]
        let plain = try corrected(.init(), color)
        assertNear(plain.recording, [153, 102, 51], 1)
        let brighter = try corrected(.init(brightness: 0.6), color), darker = try corrected(.init(brightness: -0.6), color)
        for channel in 0..<3 {
            XCTAssertGreaterThan(brighter.recording[channel], plain.recording[channel] + 20)
            XCTAssertLessThan(darker.recording[channel], plain.recording[channel] - 20)
        }
        let gray = try corrected(.init(saturation: -1), color).recording
        XCTAssertLessThanOrEqual((gray.prefix(3).max() ?? 0) - (gray.prefix(3).min() ?? 0), 2)
        let vivid = try corrected(.init(saturation: 1), color).recording
        XCTAssertGreaterThan(vivid[0] - vivid[2], plain.recording[0] - plain.recording[2] + 20)
        // Contrast pushes away from middle gray, both ways.
        XCTAssertGreaterThan(try corrected(.init(contrast: 0.8), [0.7, 0.7, 0.7]).recording[0], 185)
        XCTAssertLessThan(try corrected(.init(contrast: 0.8), [0.3, 0.3, 0.3]).recording[0], 70)
        XCTAssertLessThan(try corrected(.init(contrast: -0.8), [0.7, 0.7, 0.7]).recording[0], 172)
        for result in [brighter, darker] {
            XCTAssertEqual(result.background, plain.background, "the background keeps its color")
            assertNear(result.censor, [0, 0, 0], 0, "a black censor stays black")
        }
    }

    func testDamagedColorIsRepaired() throws {
        let color = try JSONDecoder().decode(VideoColorAdjustment.self, from: Data(#"{"brightness":7,"contrast":"high"}"#.utf8))
        XCTAssertEqual(color, VideoColorAdjustment(brightness: 1))
        let project = project { $0.color = VideoColorAdjustment(saturation: 0.2) }
        XCTAssertTrue(project.hasEdits, "a copy of the source would lose it")
        XCTAssertEqual(try XCTUnwrap(project.copy()).color, project.color)
    }
}

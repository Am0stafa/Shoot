import CoreImage
import CoreImage.CIFilterBuiltins
import XCTest

/// How a recording on its background was drawn before it could fill the canvas
/// instead: its place in the frame, the camera over it, and what lies on it.
/// Don't bring it up to date. It says what projects from then look like.
private enum Before {
    static func render(_ content: CIImage, at time: Double, compositionTime: Double, scene: VideoSceneSnapshot,
                       texts: [EffectsCompositionInstruction.TextSnapshot],
                       drawings: [EffectsCompositionInstruction.AnnotationLayerSnapshot]) -> CIImage {
        let layout = scene.layout, H = layout.canvasSize.height
        let canvas = CGRect(origin: .zero, size: layout.canvasSize)
        let cw = layout.contentSize.width, ch = layout.contentSize.height
        let crop = layout.crop
        let cropRect = CGRect(x: crop.minX * cw, y: (1 - crop.maxY) * ch, width: crop.width * cw, height: crop.height * ch)
        let videoRect = CGRect(x: layout.videoRect.minX, y: H - layout.videoRect.maxY,
                               width: layout.videoRect.width, height: layout.videoRect.height)
        let place = CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY)
            .concatenating(CGAffineTransform(scaleX: videoRect.width / max(cropRect.width, 1),
                                             y: videoRect.height / max(cropRect.height, 1)))
            .concatenating(CGAffineTransform(translationX: videoRect.minX, y: videoRect.minY))
        let source = layout.fillsEdges ? content.clampedToExtent() : content.cropped(to: cropRect)
        var video = source.transformed(by: place).cropped(to: videoRect)
        if layout.cornerRadius > 0.5 {
            let mask = CIFilter.roundedRectangleGenerator()
            mask.extent = videoRect
            mask.radius = Float(layout.cornerRadius)
            mask.color = CIColor.white
            let blend = CIFilter.blendWithAlphaMask()
            blend.inputImage = video
            blend.backgroundImage = CIImage.empty()
            blend.maskImage = mask.outputImage
            video = blend.outputImage ?? video
        }
        var composed = video.composited(over: scene.background ?? CIImage(color: CIColor.black).cropped(to: canvas))
        if let foreground = scene.foreground { composed = foreground.composited(over: composed) }
        composed = composed.cropped(to: canvas)

        let camera = state(scene.camera, at: time)
        if !camera.isIdentity || scene.camera.spans.contains(where: { $0.start <= time && time <= $0.end }) {
            composed = moved(composed, scene: scene, camera: camera, at: time)
        }

        let cameraTransform = camera.transform(canvasSize: layout.canvasSize)
        let cameraTransformCI = VideoSceneRenderer.coreImageTransform(cameraTransform, height: H)
        for text in texts {
            let r = layout.canvasRect(forContent: text.rect).applying(cameraTransform)
            let out = CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height)
            let transform = CGAffineTransform(scaleX: out.width / text.image.extent.width, y: out.height / text.image.extent.height)
                .concatenating(CGAffineTransform(translationX: out.minX, y: out.minY))
            composed = VideoSceneRenderer.withOpacity(placed(text.image, by: transform), text.opacity(at: time)).composited(over: composed)
        }
        for overlay in scene.overlays {
            guard let frame = overlay.stillImage else { continue }
            let r0 = layout.canvasRect(forContent: overlay.rect)
            let rect = CGRect(x: r0.minX, y: H - r0.maxY, width: r0.width, height: r0.height)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            var transform = CGAffineTransform(scaleX: rect.width / frame.extent.width, y: rect.height / frame.extent.height)
                .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
            if overlay.rotation != 0 {
                transform = transform.concatenating(CGAffineTransform(translationX: -center.x, y: -center.y))
                    .concatenating(CGAffineTransform(rotationAngle: -CGFloat(overlay.rotation)))
                    .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
            }
            composed = VideoSceneRenderer.withOpacity(frame.transformed(by: transform.concatenating(cameraTransformCI)),
                                                      overlay.opacity(atComposition: compositionTime)).composited(over: composed)
        }
        for drawing in drawings {
            let r0 = layout.canvasRect(forContent: drawing.rect), extent = drawing.image.extent
            let rect = CGRect(x: r0.minX, y: H - r0.maxY, width: r0.width, height: r0.height)
            let transform = CGAffineTransform(scaleX: rect.width / extent.width, y: rect.height / extent.height)
                .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)).concatenating(cameraTransformCI)
            composed = placed(drawing.image, by: transform).composited(over: composed)
        }
        return composed.cropped(to: canvas)
    }

    static func state(_ path: CameraPath, at t: Double) -> CameraState {
        guard t.isFinite, let span = path.spans.last(where: { $0.start <= t }), t <= span.end else { return .identity }
        let f = (t - span.start) / span.interval
        let i = min(span.zooms.count - 1, max(0, Int(f)))
        let j = min(span.zooms.count - 1, i + 1)
        let w = Float(max(0, min(1, f - Double(i))))
        let z = span.zooms[i] + (span.zooms[j] - span.zooms[i]) * w
        let x = span.fxs[i] + (span.fxs[j] - span.fxs[i]) * w
        let y = span.fys[i] + (span.fys[j] - span.fys[i]) * w
        return CameraState(zoom: CGFloat(max(1, z)), focus: CGPoint(x: CGFloat(x), y: CGFloat(y)))
    }

    private static func placed(_ image: CIImage, by transform: CGAffineTransform) -> CIImage {
        let scale = hypot(transform.a, transform.b)
        return scale < 0.5 ? image.transformed(by: transform, highQualityDownsample: true) : image.transformed(by: transform)
    }

    /// The camera over the finished frame, blurred by its own movement.
    private static func moved(_ picture: CIImage, scene: VideoSceneSnapshot, camera: CameraState, at time: Double) -> CIImage {
        let size = scene.layout.canvasSize, H = size.height, canvas = CGRect(origin: .zero, size: size)
        func transform(_ state: CameraState) -> CGAffineTransform {
            VideoSceneRenderer.coreImageTransform(state.transform(canvasSize: size), height: H)
        }
        let current = transform(camera), shutter = 1.0 / 40 * Double(scene.cameraMotionBlur)
        guard shutter > 0 else { return picture.transformed(by: current).cropped(to: canvas) }
        let before = transform(state(scene.camera, at: time - shutter))
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: size.width, y: 0), CGPoint(x: 0, y: H), CGPoint(x: size.width, y: H)]
        let way = corners.map { hypot($0.applying(current).x - $0.applying(before).x, $0.applying(current).y - $0.applying(before).y) }.max() ?? 0
        guard way > 1.5 else { return picture.transformed(by: current).cropped(to: canvas) }
        let samples = min(10, max(3, Int(way / 3)))
        var sum: CIImage?
        for k in 0..<samples {
            let state = state(scene.camera, at: time - shutter * (1 - Double(k) / Double(samples - 1)))
            let sample = VideoSceneRenderer.scaled(picture.transformed(by: transform(state)).cropped(to: canvas), 1 / CGFloat(samples))
            sum = sum.map { sample.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? sample
        }
        return (sum ?? picture).cropped(to: canvas)
    }
}

/// A recording that doesn't fill the canvas looks as it always did, down to the
/// last byte.
@MainActor
final class VideoFittedPictureTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private let size = CGSize(width: 480, height: 300)

    /// Fine stripes in both directions: a shift by a part of a pixel shows.
    private lazy var content: CIImage = {
        let checkers = CIFilter.checkerboardGenerator()
        checkers.color0 = CIColor(red: 0.9, green: 0.2, blue: 0.1)
        checkers.color1 = CIColor(red: 0.1, green: 0.4, blue: 0.8)
        checkers.width = 7
        return checkers.outputImage!.cropped(to: CGRect(origin: .zero, size: size))
    }()

    private func picture(_ red: CGFloat, _ green: CGFloat, _ size: CGSize) -> CIImage {
        CIImage(color: CIColor(red: red, green: green, blue: 0.5, alpha: 0.8)).cropped(to: CGRect(origin: .zero, size: size))
    }

    private func bytes(_ image: CIImage) -> [UInt8] {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        context.render(image, toBitmap: &bytes, rowBytes: w * 4, bounds: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes
    }

    /// Whether two pictures are the same. A few of a million bytes may be off by one:
    /// that much differs when a busy Mac draws one scene twice.
    private func isSame(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        guard a != b else { return true }
        var count = 0
        for i in a.indices where a[i] != b[i] {
            count += 1
            if abs(Int(a[i]) - Int(b[i])) > 1 || count > a.count / 10_000 { return false }
        }
        return true
    }

    private var pointer: CursorRecording {
        let header = CursorTelemetry.Header(sourcePointSize: size, pixelSize: size, frameRate: 30, cursorHiddenInVideo: true, overlaysInTelemetry: true)
        return CursorRecording(header: header, events: [.start(time: 0), .move(time: 0, x: 0.2, y: 0.3), .move(time: 4, x: 0.2, y: 0.3),
                                                        .move(time: 4.4, x: 0.8, y: 0.7), .move(time: 10, x: 0.8, y: 0.7)])
    }

    private func scene(_ change: (VideoProject) -> Void) throws -> (scene: VideoSceneSnapshot, project: VideoProject) {
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        project.look.frame.enabled = true
        change(project)
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: size, crop: project.crop, frame: project.look.frame))
        let overlay = VideoOverlayLayer(id: UUID(), trackID: nil, stillImage: picture(0.1, 0.9, CGSize(width: 50, height: 30)), uprightTransform: .identity,
                                        rect: CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.15), compStart: 0, duration: 10, opacity: 0.9,
                                        fadeIn: 0, fadeOut: 0, rotation: 0.3)
        let track = CursorMotion.buildTrack(from: pointer, smoothing: 0.5)
        return (VideoSceneBuilder.snapshot(project: project, layout: layout, recording: pointer, track: track, assets: VideoSceneBuilder.Assets(),
                                           art: VideoSceneArtCache(), directory: nil, drawsCursor: false, rendersOverlays: false,
                                           suspendCamera: false, webcam: nil, overlays: [overlay]), project)
    }

    func testAFittedRecordingIsDrawnAsBefore() throws {
        let zooms = [VideoZoomSegment(startTime: 1, endTime: 3, zoomLevel: 1.7, center: CGPoint(x: 0.3, y: 0.4)),
                     VideoZoomSegment(startTime: 3.5, endTime: 8, zoomLevel: 2.2, followsCursor: true, isAutomatic: true)]
        let texts = [EffectsCompositionInstruction.TextSnapshot(id: UUID(), startTime: 0, endTime: 10, rect: CGRect(x: 0.1, y: 0.7, width: 0.5, height: 0.2),
                                                                fadeIn: 0.5, fadeOut: 0.5, image: picture(0.9, 0.9, CGSize(width: 200, height: 50)))]
        let drawings = [EffectsCompositionInstruction.AnnotationLayerSnapshot(
            segmentID: UUID(), startTime: 0, endTime: 10, rect: CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.2), image: picture(0.2, 0.3, CGSize(width: 90, height: 100)),
            layerIndex: 0, fadeIn: 0, fadeOut: 0, entrance: .none, exit: .none, stagger: 0, reveal: nil)]
        let looks: [(String, (VideoProject) -> Void)] = [
            ("as it was recorded", { $0.look.frame.enabled = false }),
            ("on a background", { $0.look.frame.padding = 0.08; $0.look.frame.cornerRadius = 14 }),
            ("small in a tall canvas", { $0.look.frame.aspect = .vertical9x16 }),
            ("in a square without padding", { $0.look.frame.aspect = .square; $0.look.frame.padding = 0; $0.look.frame.cornerRadius = 0 }),
            ("off an edge", { $0.look.frame.paddingSides = VideoFramePadding(top: 0.1, left: 0.1, bottom: 0, right: 0) }),
            ("cropped", { $0.crop = CGRect(x: 0.2, y: 0.1, width: 0.6, height: 0.55); $0.look.frame.aspect = .vertical9x16 }),
        ]
        for (name, look) in looks {
            for blur in [0, 0.5, 1] {
                let (scene, _) = try scene { project in
                    look(project)
                    project.zooms = zooms
                    project.look.zoom.motionBlur = blur
                }
                XCTAssertNil(scene.layout.fill)
                for time in [0.4, 1.12, 2, 3.3, 4.25, 6, 7.9, 9.8] {
                    let now = VideoSceneRenderer.render(content: content, time: time, scene: scene, censors: [], texts: texts,
                                                        compositionTime: time, annotationLayers: drawings)
                    let before = Before.render(content, at: time, compositionTime: time, scene: scene, texts: texts, drawings: drawings)
                    XCTAssertEqual(now.extent, before.extent)
                    XCTAssertTrue(isSame(bytes(now), bytes(before)), "\(name), motion blur \(blur), at \(time) s")
                }
            }
        }
    }

    /// What says how to fill means nothing until it is turned on, or where there
    /// is nothing to fill.
    func testSettingsForFillingDontShowUntilItFills() throws {
        for (aspect, isOn) in [(VideoAspectRatio.vertical9x16, false), (.auto, true)] {
            let zoom = VideoZoomSegment(startTime: 1, endTime: 9, zoomLevel: 1.8, followsCursor: true)
            let (plain, _) = try scene { $0.look.frame.aspect = aspect; $0.zooms = [zoom] }
            let (other, _) = try scene {
                $0.look.frame.aspect = aspect
                $0.look.frame.fillsCanvas = isOn
                $0.look.frame.followsPointer = false
                $0.look.frame.windowPosition = CGPoint(x: 0.1, y: 0.9)
                $0.zooms = [zoom]
            }
            XCTAssertEqual(plain.layout, other.layout)
            for time in [0.5, 1.2, 4.2, 6] {
                let a = VideoSceneRenderer.render(content: content, time: time, scene: plain, censors: [], texts: [])
                let b = VideoSceneRenderer.render(content: content, time: time, scene: other, censors: [], texts: [])
                XCTAssertTrue(isSame(bytes(a), bytes(b)), "\(aspect) at \(time) s")
            }
        }
    }
}

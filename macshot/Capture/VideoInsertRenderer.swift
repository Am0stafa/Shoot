import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

/// One insert as the compositor draws it. It covers the whole scene, so
/// nothing that belongs to the recording (pointer, webcam, captions, texts…)
/// shows while it plays. Built on the main actor, then only read.
nonisolated final class VideoInsertLayer: @unchecked Sendable {
    enum Content {
        /// Frames of `trackID`; `transform` turns a frame of `size` upright.
        case clip(trackID: CMPersistentTrackID, size: CGSize, transform: CGAffineTransform)
        case picture(url: URL, maxPixel: Int)
        case card(VideoInsertCardText.Spec)
    }

    /// How the media sits on the canvas, in canvas pixels (bottom-left origin).
    struct Placement: Equatable {
        var rect: CGRect
        var radius: CGFloat = 0
        /// The project's frame (`VideoFrameStyle`), which the recording has
        /// too: how strong its shadow is, 0 for none, and how far it reaches.
        var shadow: Double = 0
        var shadowSize: Double = 1
        /// Its light edge, if it has one.
        var border = false
        var borderWidth: Double = 1.5
        var borderColor = VideoRGBA(1, 1, 1, 0.22)
    }

    let id: UUID
    let content: Content
    let placement: Placement
    /// Media that brings its own shape (a logo, a window with its shadow)
    /// keeps it: no rounded corners, no shadow, no border.
    let hasAlpha: Bool
    /// What shows around the media: the background, black where the edit has
    /// none, or nothing in a file with transparency.
    let backdrop: CIImage
    let compStart: Double
    let compEnd: Double
    /// Seconds it dissolves in over what plays before it, and out to what
    /// plays after it; 0 cuts.
    let dissolveIn: Double
    let dissolveOut: Double
    /// Plays right after another insert, so it dissolves in over that one's
    /// last picture and not over the recording.
    let followsInsert: Bool

    var trackID: CMPersistentTrackID? {
        if case .clip(let trackID, _, _) = content { return trackID }
        return nil
    }

    init(id: UUID, content: Content, placement: Placement, hasAlpha: Bool = false, backdrop: CIImage,
         compStart: Double, compEnd: Double, dissolveIn: Double, dissolveOut: Double, followsInsert: Bool = false) {
        self.id = id
        self.content = content
        self.placement = placement
        self.hasAlpha = hasAlpha
        self.backdrop = backdrop
        self.compStart = compStart
        self.compEnd = compEnd
        self.dissolveIn = dissolveIn
        self.dissolveOut = dissolveOut
        self.followsInsert = followsInsert
    }

    /// 0 outside `compStart..<compEnd`, 1 once dissolved in.
    func opacity(at time: Double) -> CGFloat {
        // Times get here through conversions between clocks: a rounding error
        // must not decide which of two pieces a frame belongs to.
        let slack = 0.000_001
        guard time >= compStart - slack, time < compEnd - slack else { return 0 }
        return VideoEffectTiming.opacity(at: min(max(time, compStart), compEnd - slack), start: compStart, end: compEnd,
                                         fadeIn: dissolveIn, fadeOut: dissolveOut)
    }
}

nonisolated enum VideoInsertRenderer {

    // MARK: Geometry

    /// Where a picture of `size` goes: the whole of it inside `area`, or
    /// covering all of `area`.
    static func rect(for size: CGSize, fit: VideoInsertSegment.Fit, in area: CGRect) -> CGRect {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              area.width > 0, area.height > 0 else { return area }
        let x = area.width / size.width, y = area.height / size.height
        let scale = fit == .fit ? min(x, y) : max(x, y)
        let width = size.width * scale, height = size.height * scale
        // A canvas is rounded to even pixels, so a clip exactly as large as
        // the recording would get a hairline of background on two sides. The
        // recording itself is stretched by that pixel, and so is this.
        if abs(width - area.width) <= 2, abs(height - area.height) <= 2 { return area }
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    /// Where a fitted picture goes, bottom-left origin. One of the recording's
    /// shape takes its place exactly, so joined recordings line up. Any other
    /// is shown whole, also where the recording runs off the canvas.
    static func fittedRect(for size: CGSize, in layout: VideoSceneLayout, frame: VideoFrameStyle) -> CGRect {
        let area = Self.area(in: layout, frame: frame), place = rect(for: size, fit: .fit, in: area)
        let visible = area.intersection(CGRect(origin: .zero, size: layout.canvasSize))
        return place == area || visible.isEmpty ? place : rect(for: size, fit: .fit, in: visible)
    }

    /// The part of the canvas a fitted picture may use, bottom-left origin:
    /// the recording's own place, so clips of one size line up with it. On a
    /// canvas of another shape the recording is only a column in the middle;
    /// there it is everything inside the frame's margin.
    static func area(in layout: VideoSceneLayout, frame: VideoFrameStyle) -> CGRect {
        let video = layout.videoRect, canvas = layout.canvasSize
        guard frame.aspect.ratio != nil else {
            return CGRect(x: video.minX, y: canvas.height - video.maxY, width: video.width, height: video.height)
        }
        // The padding alone. What the canvas gained along one axis to get its
        // shape isn't part of the margin.
        let sides = frame.activePaddingSides ?? VideoFramePadding(all: frame.enabled ? frame.padding : 0)
        let short = min(video.width, video.height)
        return CGRect(x: short * CGFloat(sides.left), y: short * CGFloat(sides.bottom),
                      width: canvas.width - short * CGFloat(sides.left + sides.right),
                      height: canvas.height - short * CGFloat(sides.top + sides.bottom))
    }

    // MARK: Drawing

    /// `scene` with the insert that plays at `time` over it. Once an insert is
    /// all there the result doesn't refer to `scene` at all, so the recording
    /// under it isn't rendered.
    static func cover(_ scene: CIImage, at time: Double, layers: [VideoInsertLayer],
                      frames: [CMPersistentTrackID: CIImage], canvas: CGRect) -> CIImage {
        guard !layers.isEmpty, let index = layers.firstIndex(where: { $0.contains(time) }) else { return scene }
        let layer = layers[index], opacity = layer.opacity(at: time)
        // A file that can't be shown leaves the recording's held frame.
        guard let picture = picture(of: layer, frames: frames, canvas: canvas) else { return scene }
        guard opacity < 0.999 else { return picture }
        var below = scene
        if layer.followsInsert, index > 0, time < (layer.compStart + layer.compEnd) / 2,
           let previous = self.picture(of: layers[index - 1], frames: frames, canvas: canvas) {
            below = previous
        }
        guard opacity > 0.001 else { return below }
        // Both change, not only the insert: where one can see through its
        // picture, what was there before it has to go as well.
        let dissolve = CIFilter.dissolveTransition()
        dissolve.inputImage = below
        dissolve.targetImage = picture
        dissolve.time = Float(opacity)
        return (dissolve.outputImage ?? picture).cropped(to: canvas)
    }

    /// Whether an insert hides all of the scene at `time`, so nothing of it has
    /// to be made ready.
    static func hidesScene(at time: Double, layers: [VideoInsertLayer], hasFrame: (CMPersistentTrackID) -> Bool) -> Bool {
        guard let layer = layers.first(where: { $0.contains(time) }), layer.opacity(at: time) >= 0.999 else { return false }
        switch layer.content {
        case .card: return true
        case .clip(let trackID, _, _): return hasFrame(trackID)
        case .picture(let url, let maxPixel): return VideoInsertPictures.picture(at: url, maxPixel: maxPixel) != nil
        }
    }

    /// The insert alone, covering the canvas; nil when its media has no frame.
    private static func picture(of layer: VideoInsertLayer, frames: [CMPersistentTrackID: CIImage], canvas: CGRect) -> CIImage? {
        var placement = layer.placement
        var media: CIImage
        switch layer.content {
        case .card(let spec):
            guard let text = VideoInsertCardText.image(spec) else { return layer.backdrop }
            // Whole pixels, or the text would be resampled and lose its edge.
            let place = CGAffineTransform(translationX: ((canvas.width - text.extent.width) / 2).rounded(),
                                          y: ((canvas.height - text.extent.height) / 2).rounded())
            return text.transformed(by: place).composited(over: layer.backdrop).cropped(to: canvas)
        case .clip(let trackID, let size, let transform):
            guard let frame = frames[trackID], frame.extent.width > 0, frame.extent.height > 0,
                  size.width > 0, size.height > 0 else { return nil }
            // Buffers come in the size the file is coded in, which isn't
            // always the size it is shown in (pixels that aren't square).
            let coded = CGAffineTransform(translationX: -frame.extent.minX, y: -frame.extent.minY)
                .concatenating(CGAffineTransform(scaleX: size.width / frame.extent.width, y: size.height / frame.extent.height))
            let upright = CGRect(origin: .zero, size: size).applying(transform)
            media = place(frame, by: coded.concatenating(transform), from: upright, in: placement.rect)
        case .picture(let url, let maxPixel):
            guard let still = VideoInsertPictures.picture(at: url, maxPixel: maxPixel) else { return nil }
            media = place(still.image, by: .identity, from: still.image.extent, in: placement.rect)
            if still.isTransparent { placement.radius = 0; placement.shadow = 0; placement.border = false }
        }
        if layer.hasAlpha { placement.radius = 0; placement.shadow = 0; placement.border = false }
        if placement.radius > 0.5 { media = rounded(media, placement.rect, radius: placement.radius) }
        if placement.border { media = border(of: placement, canvas: canvas).composited(over: media) }
        var below = layer.backdrop
        if placement.shadow > 0.001, let shadow = VideoInsertShadows.image(for: placement, canvas: canvas.size) {
            // The recording's shadow is drawn into its background as any
            // picture editor would, on brightness as it is seen. Blending on
            // linear light, as everything here does, would make this one
            // much lighter.
            below = shadow.composited(over: below.applyingFilter("CILinearToSRGBToneCurve"))
                .applyingFilter("CISRGBToneCurveToLinear").cropped(to: canvas)
        }
        return media.composited(over: below).cropped(to: canvas)
    }

    /// `image`, whose upright bounds are `source` once `transform` is
    /// applied, over exactly `target`. The edge pixels are repeated outwards
    /// first: scaling would blend them with nothing and leave a dark seam.
    private static func place(_ image: CIImage, by transform: CGAffineTransform, from source: CGRect, in target: CGRect) -> CIImage {
        guard source.width > 0, source.height > 0 else { return image }
        let full = transform
            .concatenating(CGAffineTransform(translationX: -source.minX, y: -source.minY))
            .concatenating(CGAffineTransform(scaleX: target.width / source.width, y: target.height / source.height))
            .concatenating(CGAffineTransform(translationX: target.minX, y: target.minY))
        let scale = hypot(full.a, full.b)
        let endless = image.clampedToExtent()
        return (scale < 0.5 ? endless.transformed(by: full, highQualityDownsample: true) : endless.transformed(by: full))
            .cropped(to: target)
    }

    private static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CIImage? {
        let shape = CIFilter.roundedRectangleGenerator()
        shape.extent = rect
        shape.radius = Float(max(0, radius))
        shape.color = CIColor.white
        return shape.outputImage
    }

    private static func rounded(_ image: CIImage, _ rect: CGRect, radius: CGFloat) -> CIImage {
        guard let mask = roundedRect(rect, radius: min(radius, min(rect.width, rect.height) / 2)) else { return image }
        let blend = CIFilter.blendWithAlphaMask()
        blend.inputImage = image
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = mask
        return blend.outputImage ?? image
    }

    /// The recording's edge highlight (`VideoSceneArtCache`), around `rect`.
    private static func border(of placement: VideoInsertLayer.Placement, canvas: CGRect) -> CIImage {
        let rect = placement.rect, line = placement.borderColor
        let width = max(1, min(canvas.width, canvas.height) / 1080 * CGFloat(placement.borderWidth))
        let outer = min(placement.radius, min(rect.width, rect.height) / 2)
        guard let inside = roundedRect(rect.insetBy(dx: width, dy: width), radius: outer - width) else { return CIImage.empty() }
        let ring = CIFilter.sourceOutCompositing()
        ring.inputImage = rounded(CIImage(color: CIColor(red: CGFloat(line.r), green: CGFloat(line.g), blue: CGFloat(line.b))).cropped(to: rect),
                                  rect, radius: outer)
        ring.backgroundImage = inside
        return VideoSceneRenderer.withOpacity(ring.outputImage?.cropped(to: rect) ?? CIImage.empty(), CGFloat(line.a))
    }
}

extension VideoInsertLayer {
    nonisolated func contains(_ time: Double) -> Bool {
        let slack = 0.000_001
        return time >= compStart - slack && time < compEnd - slack
    }
}

// MARK: - Shadows

/// The shadow under a fitted insert, the same two layers the recording's
/// frame casts (`VideoSceneArtCache`). Blurred that much it holds no detail,
/// so it is drawn small and scaled up: one at canvas size for every picture
/// of an edit would take hundreds of megabytes.
nonisolated enum VideoInsertShadows {
    private static let cache: NSCache<NSString, CIImage> = {
        let cache = NSCache<NSString, CIImage>()
        cache.countLimit = 24
        return cache
    }()

    static func image(for placement: VideoInsertLayer.Placement, canvas: CGSize) -> CIImage? {
        let key = "\(canvas)|\(placement.rect)|\(placement.radius)|\(placement.shadow)|\(placement.shadowSize)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let scale = min(1, 1280 / max(canvas.width, canvas.height, 1))
        let width = Int((canvas.width * scale).rounded(.up)), height = Int((canvas.height * scale).rounded(.up))
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let sx = CGFloat(width) / canvas.width, sy = CGFloat(height) / canvas.height
        let rect = CGRect(x: placement.rect.minX * sx, y: placement.rect.minY * sy,
                          width: placement.rect.width * sx, height: placement.rect.height * sy)
        let radius = min(placement.radius * sx, min(rect.width, rect.height) / 2)
        let unit = CGFloat(min(width, height)) / 1080 * CGFloat(placement.shadowSize), strength = CGFloat(placement.shadow)
        // The shape itself lies outside the bitmap and only its shadow falls
        // into it: a dark shape under the picture would show at its edge.
        let away = CGFloat(width) * 2
        context.addRect(CGRect(x: 0, y: 0, width: width, height: height))
        context.clip()
        for (offset, blur, alpha) in [(4 + 18 * strength, 18 + 70 * strength, 0.28 + 0.4 * strength),
                                      (3, 6 + 8 * strength, 0.18 + 0.2 * strength)] {
            context.saveGState()
            context.setShadow(offset: CGSize(width: away, height: -unit * offset), blur: unit * blur,
                              color: CGColor(gray: 0, alpha: alpha))
            context.addPath(CGPath(roundedRect: rect.offsetBy(dx: -away, dy: 0), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillPath()
            context.restoreGState()
        }
        guard let bitmap = context.makeImage() else { return nil }
        let image = CIImage(cgImage: bitmap)
            .clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: canvas.width / CGFloat(width), y: canvas.height / CGFloat(height)))
            .cropped(to: CGRect(origin: .zero, size: canvas))
        cache.setObject(image, forKey: key)
        return image
    }
}

// MARK: - Pictures

/// Inserted pictures, decoded no larger than they are drawn and kept only
/// while they fit into 256 MB together: an edit may hold any number of them.
nonisolated enum VideoInsertPictures {
    final class Picture: Sendable {
        let image: CIImage
        /// Has pixels one can see through. Most screenshots carry an alpha
        /// channel that is opaque everywhere.
        let isTransparent: Bool
        init(image: CIImage, isTransparent: Bool) { self.image = image; self.isTransparent = isTransparent }
    }

    private static let cache: NSCache<NSString, Picture> = {
        let cache = NSCache<NSString, Picture>()
        cache.totalCostLimit = 256 << 20
        return cache
    }()
    /// One decode at a time: the compositor and a prefetch asking for the
    /// same large photo must not both unpack it.
    private static let decoding = NSLock()

    static func picture(at url: URL, maxPixel: Int) -> Picture? {
        let key = "\(maxPixel)|\(url.path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        decoding.lock()
        defer { decoding.unlock() }
        if let cached = cache.object(forKey: key) { return cached }
        guard let bitmap = VideoStillImage.load(url, maxPixel: maxPixel) else { return nil }
        let picture = Picture(image: CIImage(cgImage: bitmap), isTransparent: isTransparent(bitmap))
        cache.setObject(picture, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
        return picture
    }

    /// Decodes pictures before the playhead reaches them.
    static func prefetch(_ pictures: [(url: URL, maxPixel: Int)]) {
        let wanted = pictures.filter { cache.object(forKey: "\($0.maxPixel)|\($0.url.path)" as NSString) == nil }
        guard !wanted.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            for entry in wanted { autoreleasepool { _ = picture(at: entry.url, maxPixel: entry.maxPixel) } }
        }
    }

    private static func isTransparent(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let side = 64
        var alpha = [UInt8](repeating: 0, count: side * side)
        return alpha.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return bytes.contains { $0 < 250 }
        }
    }
}

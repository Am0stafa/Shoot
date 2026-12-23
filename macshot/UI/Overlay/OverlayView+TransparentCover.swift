import Cocoa

/// Censors that make the picture see-through (`TransparentCover`).
extension OverlayView {

    /// The style of the next censor.
    var currentCensorMode: CensorMode { offered(.current) }

    /// `mode`, or Solid on a canvas that doesn't have it.
    func offered(_ mode: CensorMode) -> CensorMode { offers(mode) ? mode : .solid }

    // MARK: - Beautify

    /// Runs `draw`, a part of the Beautify preview, with what will be behind the picture in place
    /// of the squares.
    func showingBeautifyBackground(_ draw: () -> Void) {
        let covers = (annotations + [activeAnnotation].compactMap { $0 }).filter(\.isTransparentCover)
        guard !covers.isEmpty, showsBeautifyBackground else { return draw() }
        let config = beautifyConfig
        let picture = exportsSnappedWindow ? snappedWindowImageRect : selectionRect
        let canvas = beautifyShadowedWindowCanvas ?? picture.insetBy(dx: -config.padding, dy: -config.padding)
        lazy var mesh = BeautifyRenderer.prerenderBackground(
            config: config, width: Int(canvas.width), height: Int(canvas.height))
        TransparentCover.showing({ context in
            if config.mode == .window, !config.isWindowSnap {
                // The body of the window that Beautify draws around it.
                context.setFillColor(NSColor(white: 0.97, alpha: 1).cgColor)
                context.fill(picture)
                return
            }
            BeautifyRenderer.drawGradientBackground(in: canvas, config: config, context: context, prerenderedMesh: mesh)
            if config.systemShadowInsets == nil {
                Self.drawBeautifyShadow(of: picture, without: covers, config: config, in: context)
            }
        }, draw)
    }

    private var showsBeautifyBackground: Bool { beautifyEnabled && beautifyConfig.backgroundEnabled }

    /// What the rest of the picture casts into its holes. The shadow is made from its transparency.
    private static func drawBeautifyShadow(of picture: NSRect, without covers: [Annotation], config: BeautifyConfig,
                                           in context: CGContext) {
        let radius = config.shadowRadius, corner = config.isWindowSnap ? 10 : config.cornerRadius
        guard radius > 0 else { return }
        for (offset, blur, alpha) in [
            (BeautifyRenderer.shadowOffset(for: radius), radius, BeautifyRenderer.shadowAlpha(for: radius)),
            (BeautifyRenderer.contactShadowOffset(for: radius), BeautifyRenderer.contactShadowBlur(for: radius),
             BeautifyRenderer.contactShadowAlpha(for: radius)),
        ] {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -offset), blur: blur,
                              color: NSColor.black.withAlphaComponent(alpha).cgColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: picture, xRadius: corner, yRadius: corner).fill()
            context.setBlendMode(.clear)
            for cover in covers { cover.drawCover(in: context) { context.fill($0) } }
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }

    // MARK: - JPEG

    /// JPEG has no transparency. Says so when the first see-through area appears in a picture that
    /// will be saved as one.
    func warnAboutJPEG(since before: [Annotation] = []) {
        guard annotations.contains(where: \.isTransparentCover), !before.contains(where: \.isTransparentCover),
              ImageEncoder.format == .jpeg, !showsBeautifyBackground else { return }
        showOverlayError(ImageEncoder.jpegTransparencyWarning, isError: false)
    }
}

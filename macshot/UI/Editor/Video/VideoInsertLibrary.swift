import AVFoundation
import CoreImage
import ImageIO

/// The media of a project's inserts, for the preview and for exports: what
/// the timeline builder places and what the compositor draws. A file that is
/// gone or damaged is left out here, so it can never fail an export: the
/// recording's held frame shows instead, and the inspector says so.
@MainActor
final class VideoInsertLibrary {
    private enum Media {
        /// `size` is a frame's own, `transform` turns it upright.
        case clip(asset: AVAsset, size: CGSize, transform: CGAffineTransform, upright: CGSize, hasAlpha: Bool)
        case picture(url: URL, size: CGSize)
    }

    private let document: VideoEditorDocument
    /// Loaded once per insert; an insert whose file is replaced keeps its id,
    /// so the file name is part of what was loaded.
    private var loaded: [UUID: (fileName: String, media: Media)] = [:]
    /// The project's background without the recording's shadow on it.
    private let art = VideoSceneArtCache()

    init(document: VideoEditorDocument) { self.document = document }

    /// Whether the insert's file is there and can be shown.
    func isReadable(_ insert: VideoInsertSegment) -> Bool {
        insert.kind == .card || media(for: insert) != nil
    }

    // MARK: Timeline

    /// What the builder needs of every insert.
    func inputs(for project: VideoProject) -> [VideoCompositionBuilder.InsertInput] {
        let ids = Set(project.inserts.map(\.id))
        for id in Array(loaded.keys) where !ids.contains(id) { loaded.removeValue(forKey: id) }
        return project.inserts.map { insert in
            var asset: AVAsset?
            if case .clip(let clip, _, _, _, _)? = media(for: insert) { asset = clip }
            return .init(id: insert.id, asset: asset, mediaStart: insert.mediaStart)
        }
    }

    // MARK: Pictures

    /// The inserts of `project` as the compositor draws them, in playing order.
    func layers(for project: VideoProject, layout: VideoSceneLayout,
                placements: [UUID: VideoCompositionBuilder.InsertPlacement],
                options: VideoRenderPlanner.Options) -> [VideoInsertLayer] {
        // Cropping works on the recording's own picture.
        guard !project.inserts.isEmpty, !options.showUncropped else { return [] }
        let byID = Dictionary(project.inserts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let edit = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        // Where the recording fills the canvas, a clip has all of it: one of the canvas's
        // shape fills it too, and another one is fitted on the background, because
        // cutting off its sides could hide what it is about.
        let frame = layout.fill == nil ? project.look.frame : project.look.frame.unframed
        var result: [VideoInsertLayer] = []
        for (index, piece) in edit.enumerated() {
            // A piece's first half is where its insert starts.
            guard let id = piece.insertID, index == 0 || edit[index - 1].insertID != id,
                  let insert = byID[id], let place = placements[id],
                  let content = content(of: insert, track: place.trackID, layout: layout, frame: frame) else { continue }
            let last = edit[index...].prefix { $0.insertID == id }.endIndex - 1
            // What plays on either side: nothing at the edges of the edit,
            // where a dissolve would start from a frame that isn't part of
            // it; another insert, which hands over by itself.
            let before = index > 0 ? edit[index - 1] : nil, after = last + 1 < edit.count ? edit[last + 1] : nil
            func shownInsert(_ piece: VideoSpeeds.Piece?) -> Bool {
                guard let neighbour = piece?.insertID.flatMap({ byID[$0] }) else { return false }
                return isReadable(neighbour)
            }
            result.append(VideoInsertLayer(
                id: id, content: content.content, placement: content.placement, hasAlpha: content.hasAlpha,
                backdrop: backdrop(for: insert, project: project, layout: layout, transparent: options.transparentBackground),
                compStart: place.compStart, compEnd: place.compEnd,
                dissolveIn: before == nil ? 0 : insert.transition,
                dissolveOut: after == nil || shownInsert(after) ? 0 : insert.transition,
                followsInsert: shownInsert(before)))
        }
        if !options.exactPointer { prefetch(result) }
        return result
    }

    private func content(of insert: VideoInsertSegment, track: CMPersistentTrackID?, layout: VideoSceneLayout, frame: VideoFrameStyle)
        -> (content: VideoInsertLayer.Content, placement: VideoInsertLayer.Placement, hasAlpha: Bool)? {
        let canvas = CGRect(origin: .zero, size: layout.canvasSize)
        func placement(for size: CGSize) -> VideoInsertLayer.Placement {
            guard insert.fit == .fit else { return .init(rect: VideoInsertRenderer.rect(for: size, fit: .fill, in: canvas)) }
            return .init(rect: VideoInsertRenderer.fittedRect(for: size, in: layout, frame: frame), radius: layout.cornerRadius,
                         shadow: frame.enabled ? frame.shadow : 0, shadowSize: frame.shadowSize,
                         border: frame.enabled && frame.border, borderWidth: frame.borderWidth, borderColor: frame.borderColor)
        }
        if insert.kind == .card {
            let text = VideoInsertCardText.Spec(title: insert.card.title, subtitle: insert.card.subtitle, color: insert.card.textColor,
                                                width: Int(canvas.width), height: Int(canvas.height))
            return (.card(text), .init(rect: canvas), false)
        }
        switch media(for: insert) {
        case .clip(_, let size, let transform, let upright, let hasAlpha)?:
            guard let track else { return nil }
            return (.clip(trackID: track, size: size, transform: transform), placement(for: upright), hasAlpha)
        case .picture(let url, let size)?:
            let placement = placement(for: size)
            // As many pixels as it covers, and never more than a canvas can hold.
            let area = Double(placement.rect.width * placement.rect.height), limit = Double(VideoSceneGeometry.maxDimension * VideoSceneGeometry.maxDimension)
            let long = Double(max(placement.rect.width, placement.rect.height)) * min(1, (limit / max(area, 1)).squareRoot())
            return (.picture(url: url, maxPixel: max(16, Int(long.rounded(.up)))), placement, false)
        case nil:
            return nil
        }
    }

    private func backdrop(for insert: VideoInsertSegment, project: VideoProject, layout: VideoSceneLayout, transparent: Bool) -> CIImage {
        let canvas = CGRect(origin: .zero, size: layout.canvasSize)
        func color(_ c: VideoRGBA) -> CIImage {
            CIImage(color: CIColor(red: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b))).cropped(to: canvas)
        }
        if insert.kind == .card, !insert.card.usesProjectBackground { return color(insert.card.background) }
        // A file with transparency has no background here either.
        guard !transparent else { return CIImage(color: .clear).cropped(to: canvas) }
        // Without a frame the recording fills the canvas, and what a clip of
        // another shape leaves free is black, as in any player. A card asked
        // for the project's background gets it either way.
        guard insert.kind == .card || project.look.frame.drawsBackground else { return color(.black) }
        var plain = VideoFrameStyle()
        plain.enabled = false
        plain.background = project.look.frame.background
        // Only the canvas and the style count, so moving the recording on its
        // background doesn't draw this again.
        let full = VideoSceneLayout(contentSize: layout.canvasSize, crop: CGRect(x: 0, y: 0, width: 1, height: 1),
                                    canvasSize: layout.canvasSize, videoRect: canvas, cornerRadius: 0, drawsBackground: true)
        return art.art(layout: full, frame: plain, directory: document.projectDirectory).background ?? color(.black)
    }

    /// Pictures decode when they are first drawn. While that is fine for an
    /// export, playback would stall for a moment on a large photo.
    private func prefetch(_ layers: [VideoInsertLayer]) {
        VideoInsertPictures.prefetch(layers.compactMap { layer in
            if case .picture(let url, let maxPixel) = layer.content { return (url, maxPixel) }
            return nil
        })
    }

    // MARK: Files

    private func media(for insert: VideoInsertSegment) -> Media? {
        guard insert.kind != .card, let url = document.projectMediaURL(insert.fileName),
              FileManager.default.fileExists(atPath: url.path) else {
            loaded.removeValue(forKey: insert.id)
            return nil
        }
        if let cached = loaded[insert.id], cached.fileName == insert.fileName { return cached.media }
        guard let media = insert.kind == .picture ? Self.picture(url) : Self.clip(url) else {
            loaded.removeValue(forKey: insert.id)
            return nil
        }
        loaded[insert.id] = (insert.fileName, media)
        return media
    }

    private static func picture(_ url: URL) -> Media? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let size = VideoStillImage.uprightSize(properties) else { return nil }
        return .picture(url: url, size: size)
    }

    private static func clip(_ url: URL) -> Media? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = asset.tracks(withMediaType: .video).first, isWhole(track, url),
              let upright = VideoRenderGeometry.layout(sourceSize: track.naturalSize, preferredTransform: track.preferredTransform)
        else { return nil }
        let formats = track.formatDescriptions as? [CMFormatDescription] ?? []
        return .clip(asset: asset, size: track.naturalSize, transform: upright.coreImageTransform, upright: upright.uprightSize,
                     hasAlpha: VideoOverlayEditing.hasAlpha(formatDescriptions: formats))
    }

    /// Whether the file reaches as far as its index says. One that was cut
    /// short (an interrupted copy or download) opens normally and then fails
    /// the export that reads it.
    private static func isWhole(_ track: AVAssetTrack, _ url: URL) -> Bool {
        guard track.canProvideSampleCursors, let cursor = track.makeSampleCursorAtLastSampleInDecodeOrder(),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value else { return true }
        let range = cursor.currentSampleStorageRange
        return range.offset < 0 || range.offset + range.length <= size
    }
}

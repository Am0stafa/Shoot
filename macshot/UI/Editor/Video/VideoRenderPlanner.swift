import AppKit
import AVFoundation
import CoreImage
import ImageIO

/// Turns a project into AVFoundation compositions. Preview and every export
/// use the same planner, so what plays is what saves.
@MainActor
final class VideoRenderPlanner {
    struct Options {
        /// Output scale relative to the native canvas (preview uses < 1).
        var scale: CGFloat = 1
        /// Show the whole canvas with no camera motion (editing spatial items).
        var suspendCamera = false
        /// `suspendCamera` for something that lies on the webcam: it is edited
        /// there.
        var keepsCameraLayouts = false
        /// Where the window of a filled canvas stays, in source pixels, while the
        /// stage works on something that decides where it goes.
        var heldWindow: CGPoint?
        /// Crop editing: show the full uncropped recording without a frame.
        var showUncropped = false
        /// Text segment currently being typed inline, hidden from the render.
        var hiddenTextID: UUID?
        /// Annotation segment currently open for editing, hidden from the
        /// render (mirrors `hiddenTextID`; unused until an editing UI needs it).
        var hiddenAnnotationID: UUID?
        /// Exports wait for the exact pointer track instead of showing the
        /// previous one while a long take recomputes.
        var exactPointer = false
        /// An exact output size the scene is fitted into, instead of `scale`.
        var canvas: CGSize?
        /// Longest side the file's encoder takes.
        var maxDimension = VideoSceneGeometry.maxDimension
        /// Leaves the canvas clear where the background would be, for a file
        /// with transparency.
        var transparentBackground = false
        /// Of the drawings, only what hides something. For a picture to draw on
        /// (`VideoEditorExporter.recordingPicture`).
        var coversOnly = false
    }

    private let document: VideoEditorDocument
    private let art = VideoSceneArtCache()
    /// Media of the clips, pictures and cards between recorded moments.
    private(set) lazy var inserts = VideoInsertLibrary(document: document)
    private lazy var assets = VideoSceneBuilder.makeAssets(recording: document.recording)
    private var textCache: [UUID: (spec: VideoTextRasterizer.Spec, image: CIImage)] = [:]

    /// One cached per-annotation layer: its image plus the metadata needed
    /// to rebuild an `AnnotationLayerSnapshot` for the segment's current
    /// timing every frame without re-rasterizing.
    private struct AnnotationLayerCache {
        let image: CIImage
        let rect: CGRect
        let reveal: EffectsCompositionInstruction.AnnotationLayerSnapshot.Reveal?
        let isCover: Bool
    }
    private struct AnnotationCacheEntry {
        let spec: VideoAnnotationRasterizer.Spec
        /// Full-frame, under `layers`.
        let bases: [(image: CIImage, isCover: Bool)]
        let layers: [AnnotationLayerCache]
        /// Center of the union of `layers`' content rects — the drawing's
        /// pivot for the segment's stage transform. `nil` (falls back to the
        /// canvas center) when there are no per-annotation layers.
        let pivot: CGPoint
        /// See `VideoAnnotationRasterizer.RenderResult`.
        let magnified: [CGRect]
        let hides: [VideoAnnotationRasterizer.HiddenPlace]
    }
    private var annotationCache: [UUID: AnnotationCacheEntry] = [:]
    private var coverStarts: [Double: Double] = [:]
    /// Seconds.
    private static let longestUnnoticed = 0.1
    private var cameraAsset: AVAsset?
    private let cameraArt = CameraLayoutArt()
    /// Finds the person for the camera's background effect. The preview and
    /// each export have their own.
    private var cameraMatte: CameraMatte?
    /// Tests and the probe bring their own masks.
    static var cameraSegmenter: () -> any CameraSegmenting = { VisionPersonSegmenter() }
    /// Called off the main thread when the preview showed a frame without
    /// its own mask, and could now show it with it.
    var onLateCameraMask: (@Sendable () -> Void)? { didSet { cameraMatte?.onLateMask(onLateCameraMask) } }
    /// Loaded video-overlay assets, keyed by segment id so an in-place file
    /// swap (same id, new `fileName`) reloads rather than reusing a stale asset.
    private var overlayAssets: [UUID: (fileName: String, asset: AVAsset)] = [:]
    /// Decoded still-image overlays, cached by file name (loaded once).
    private var overlayImageCache: [String: CIImage] = [:]

    init(document: VideoEditorDocument) {
        self.document = document
        if let url = document.cameraURL { cameraAsset = AVURLAsset(url: url) }
    }

    var hasCamera: Bool { cameraAsset != nil }

    /// Source seconds with a camera picture, and whether the very ends of the
    /// take hold one the camera did not record (`CameraEnds`).
    private lazy var cameraTime: (range: ClosedRange<Double>, isHeld: Bool)? = {
        guard let camera = cameraAsset?.tracks(withMediaType: .video).first,
              let recording = document.asset.tracks(withMediaType: .video).first else { return nil }
        return VideoCompositionBuilder.CameraEnds.covered(camera: camera, recording: recording)
    }()

    func cameraHasPicture(at time: Double) -> Bool { cameraTime?.range.contains(time) == true }

    /// Part of the preview's structure: only layouts need those held pictures.
    func holdsCameraEnds(_ project: VideoProject) -> Bool {
        !project.cameraLayouts.isEmpty && cameraTime?.isHeld == true
    }

    /// Scene layout of `project` at an output scale.
    func layout(for project: VideoProject, scale: CGFloat = 1, showUncropped: Bool = false,
                maxDimension: CGFloat = VideoSceneGeometry.maxDimension) -> VideoSceneLayout? {
        var frame = project.look.frame
        var crop = project.crop
        if showUncropped {
            frame = VideoFrameStyle()
            crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return VideoSceneGeometry.layout(contentSize: document.contentSize, crop: crop, frame: frame, scale: scale,
                                         maxDimension: maxDimension)
    }

    /// Scene layout an export with `options` renders.
    func layout(for project: VideoProject, options: Options) -> VideoSceneLayout? {
        guard let canvas = options.canvas else {
            return layout(for: project, scale: options.scale, showUncropped: options.showUncropped,
                          maxDimension: options.maxDimension)
        }
        return layout(for: project, showUncropped: options.showUncropped, maxDimension: options.maxDimension)?.fitted(into: canvas)
    }

    /// Exact canvas of `project` at scale 1, before rounding: export scales
    /// are relative to it.
    func nativeCanvasSize(for project: VideoProject, maxDimension: CGFloat = VideoSceneGeometry.maxDimension) -> CGSize? {
        VideoSceneGeometry.nativeCanvasSize(contentSize: document.contentSize, crop: project.crop,
                                            frame: project.look.frame, maxDimension: maxDimension)
    }

    /// Kept source ranges → timeline pieces for a trim range, with the
    /// project's inserts between them.
    static func pieces(project: VideoProject, from start: Double, to end: Double) -> [VideoSpeeds.Piece] {
        let kept = VideoCuts.keptRanges(trimStart: start, trimEnd: end, cuts: project.cuts)
        let recording = VideoSpeeds.pieces(keptRanges: kept, speeds: project.speeds, freezes: project.freezes)
        return VideoInsertPlan.adding(project.inserts, to: recording,
                                      trimStart: project.trimStart, trimEnd: project.trimEnd)
    }

    /// - Parameter isPreview: Whether this is for the player. Its composition
    ///   holds the whole recording, and a muted recording stays in it, silenced
    ///   by the mix, so that muting never swaps the player item.
    func processed(project: VideoProject, from start: Double, to end: Double,
                   includeAudio: Bool, isPreview: Bool = false) throws -> VideoCompositionBuilder.Result {
        let underWay = overlaysUnderWay(project: project, at: start)
        var result = try VideoCompositionBuilder.build(asset: document.asset, pieces: Self.pieces(project: project, from: start, to: end),
                                                       includeAudio: includeAudio && (isPreview || !project.muted),
                                                       sourceFrameDuration: document.frameDuration,
                                                       camera: cameraAsset, overlays: videoOverlayInputs(project: project, underWay: underWay),
                                                       holdsCameraEnds: holdsCameraEnds(project),
                                                       inserts: inserts.inputs(for: project), insertAudio: includeAudio,
                                                       microphone: document.sounds.cleanedMicrophone(for: project)?.tracks.first)
        result.overlaysUnderWay = underWay
        if includeAudio { document.sounds.addSounds(to: &result, project: project, isPreview: isPreview) }
        return result
    }

    /// The overlays that begin before `start` and are still on screen then,
    /// like a logo that a later trim start cuts into, each with when it began
    /// on the clock of a timeline from `start` on: before 0. The preview's
    /// timeline holds the whole recording and shows them, so a file has to.
    private func overlaysUnderWay(project: VideoProject, at start: Double) -> [UUID: Double] {
        let earlier = project.overlays.filter { $0.startTime < start }
        guard !earlier.isEmpty else { return [:] }
        let whole = VideoSoundPlacement.timeMap(of: Self.pieces(project: project, from: 0, to: document.duration))
        let begin = VideoTimelineMapping(entries: whole).compositionTime(at: start)
        var result: [UUID: Double] = [:]
        for overlay in earlier {
            // Nil: its start was cut out, and it isn't shown at all.
            guard let time = VideoCompositionBuilder.compositionTime(forSource: overlay.startTime, timeMap: whole, afterInserts: true),
                  time < begin, begin - time < overlay.duration else { continue }
            result[overlay.id] = time - begin
        }
        return result
    }

    /// Loads (and caches) each video-kind overlay's own media as an asset,
    /// the way `cameraAsset` is loaded once from `document.cameraURL`. Image
    /// overlays don't need a composition track, so they're excluded here.
    private func videoOverlayInputs(project: VideoProject, underWay: [UUID: Double]) -> [VideoCompositionBuilder.OverlayInput] {
        var live = Set<UUID>()
        var inputs: [VideoCompositionBuilder.OverlayInput] = []
        for segment in project.overlays where segment.kind == .video {
            guard let url = document.overlayURL(for: segment) else { continue }
            live.insert(segment.id)
            let asset: AVAsset
            if let cached = overlayAssets[segment.id], cached.fileName == segment.fileName {
                asset = cached.asset
            } else {
                asset = AVURLAsset(url: url)
                overlayAssets[segment.id] = (segment.fileName, asset)
            }
            inputs.append(.init(id: segment.id, asset: asset, startTime: segment.startTime,
                                duration: segment.duration, mediaStart: segment.mediaStart, earlierStart: underWay[segment.id]))
        }
        for key in Array(overlayAssets.keys) where !live.contains(key) { overlayAssets.removeValue(forKey: key) }
        return inputs
    }

    /// Complete video composition for a processed timeline.
    func videoComposition(project: VideoProject, processed: VideoCompositionBuilder.Result,
                          options: Options, frameDuration: CMTime? = nil,
                          onTrackReady: @escaping () -> Void = {}) throws -> AVMutableVideoComposition {
        guard let layout = layout(for: project, options: options) else {
            throw VideoCompositionRendering.RenderError.invalidGeometry
        }
        let scene = snapshot(project: project, layout: layout, options: options,
                             webcamTrackID: processed.cameraTrack?.trackID, timeMap: processed.timeMap,
                             overlayPlacements: processed.overlayPlacements, overlaysUnderWay: processed.overlaysUnderWay,
                             onTrackReady: onTrackReady)
        scene.inserts = inserts.layers(for: project, layout: layout, placements: processed.insertPlacements, options: options)
        let censors = censorSnapshots(project)
        let texts = textSnapshots(project: project, layout: layout, hidden: options.hiddenTextID, camera: scene.camera)
        let annotations = annotationLayers(project: project, layout: layout, hidden: options.hiddenAnnotationID, camera: scene.camera)
            .filter { $0.isCover || !options.coversOnly }
        return try VideoCompositionRendering.sceneComposition(asset: processed.composition, track: processed.videoTrack,
            frameDuration: frameDuration ?? document.frameDuration, timeMap: processed.timeMap, scene: scene,
            censorSegments: censors, textSnapshots: texts, annotationLayers: annotations,
            fade: editFade(project: project, options: options, timeMap: processed.timeMap, frameDuration: frameDuration))
    }

    /// Composition over the untouched source asset (no timeline edits). Still
    /// image overlays can render here (their timing is computed straight from
    /// `timeMap`); video overlays need their own composition track and can't
    /// — none will be in `project.overlays` when this path is chosen, since
    /// their presence forces the processed-composition path instead.
    func sourceComposition(project: VideoProject, track: AVAssetTrack,
                           timeMap: [EffectsCompositionInstruction.TimeMapEntry], options: Options,
                           onTrackReady: @escaping () -> Void = {}) throws -> AVMutableVideoComposition {
        guard let layout = layout(for: project, scale: options.scale, showUncropped: options.showUncropped) else {
            throw VideoCompositionRendering.RenderError.invalidGeometry
        }
        let scene = snapshot(project: project, layout: layout, options: options, webcamTrackID: nil,
                             timeMap: timeMap, onTrackReady: onTrackReady)
        let censors = censorSnapshots(project)
        let texts = textSnapshots(project: project, layout: layout, hidden: options.hiddenTextID, camera: scene.camera)
        let annotations = annotationLayers(project: project, layout: layout, hidden: options.hiddenAnnotationID, camera: scene.camera)
            .filter { $0.isCover || !options.coversOnly }
        return try VideoCompositionRendering.sceneComposition(asset: document.asset, track: track,
            frameDuration: document.frameDuration, timeMap: timeMap, scene: scene,
            censorSegments: censors, textSnapshots: texts, annotationLayers: annotations,
            fade: editFade(project: project, options: options, timeMap: timeMap))
    }

    /// The fade of the whole edit. Left out while something is placed or
    /// cropped, where it would hide what is being worked on.
    private func editFade(project: VideoProject, options: Options,
                          timeMap: [EffectsCompositionInstruction.TimeMapEntry], frameDuration: CMTime? = nil) -> VideoEditFade? {
        guard !options.suspendCamera, !options.showUncropped else { return nil }
        return VideoEditFade(start: VideoTimelineMapping(entries: timeMap).compositionTime(at: project.trimStart),
                             duration: Self.outputDuration(project: project), fadeIn: project.fadeIn, fadeOut: project.fadeOut,
                             frameDuration: (frameDuration ?? document.frameDuration).seconds,
                             isTransparent: options.transparentBackground)
    }

    func snapshot(project: VideoProject, layout: VideoSceneLayout, options: Options,
                  webcamTrackID: CMPersistentTrackID?,
                  timeMap: [EffectsCompositionInstruction.TimeMapEntry] = [],
                  overlayPlacements: [UUID: VideoCompositionBuilder.OverlayPlacement] = [:],
                  overlaysUnderWay: [UUID: Double] = [:],
                  onTrackReady: @escaping () -> Void = {}) -> VideoSceneSnapshot {
        let track = options.exactPointer ? document.cursorTrackForExport(of: project) : document.cursorTrack(onReady: onTrackReady)
        var webcam: VideoWebcamLayer?
        if let id = webcamTrackID, let cameraTrack = cameraAsset?.tracks(withMediaType: .video).first,
           let upright = VideoRenderGeometry.layout(sourceSize: cameraTrack.naturalSize,
                                                     preferredTransform: cameraTrack.preferredTransform) {
            webcam = VideoWebcamLayer(trackID: id, style: project.look.camera,
                                      uprightTransform: upright.coreImageTransform, uprightSize: upright.uprightSize,
                                      placement: document.cameraPlacement, matte: matte(for: project, options: options))
        }
        let overlays = overlayLayers(project: project, timeMap: timeMap, overlayPlacements: overlayPlacements, underWay: overlaysUnderWay)
        // Crop and spatial editing show the recording in its usual place.
        let cameraLayouts = webcam == nil || options.suspendCamera && !options.keepsCameraLayouts || options.showUncropped ? nil
            : cameraArt.layouts(path: CameraLayoutPath(project: project, camera: cameraTime?.range), layout: layout,
                                look: project.look, directory: document.projectDirectory, transparent: options.transparentBackground)
        let follow = followPath(for: project, layout: layout, held: options.heldWindow, track: track)
        return VideoSceneBuilder.snapshot(project: project, layout: layout, recording: document.recording, track: track,
                                          assets: assets, art: art, directory: document.projectDirectory,
                                          drawsCursor: document.cursorIsEditable && !options.showUncropped,
                                          rendersOverlays: document.overlaysAreEditable,
                                          suspendCamera: options.suspendCamera || options.showUncropped,
                                          webcam: webcam, overlays: overlays, cameraLayouts: cameraLayouts, follow: follow,
                                          transparentBackground: options.transparentBackground)
    }

    /// Where the window of a filled canvas goes, or stays while the stage holds it.
    private func followPath(for project: VideoProject, layout: VideoSceneLayout, held: CGPoint?, track: CursorTrack?) -> VideoFollowPath? {
        if let held, let window = layout.fill { return VideoFollowPath(window: window, from: held) }
        return document.followPaths.path(for: project, layout: layout,
                                         zooms: VideoSceneBuilder.zooms(of: project, layout: layout, track: track),
                                         track: track, duration: document.duration)
    }

    /// The way of the preview's window at the moment; nil when the recording
    /// doesn't fill the canvas.
    func shownPath(options: Options) -> VideoFollowPath? {
        guard !options.showUncropped, let layout = layout(for: document.project) else { return nil }
        return followPath(for: document.project, layout: layout, held: options.heldWindow, track: document.readyCursorTrack)
    }

    /// Whether what is selected lies on the webcam instead of the recording while
    /// the playhead is at a source time. What hides something only does while the
    /// webcam fills the picture.
    func selectionLiesOnWebcam(at time: Double) -> Bool {
        guard let selection = document.selection else { return false }
        let project = document.project, start: Double?
        switch selection {
        case .text(let id): start = project.texts.first { $0.id == id }?.startTime
        case .overlay(let id): start = project.overlays.first { $0.id == id }?.startTime
        case .annotation(let id): start = project.annotations.first { $0.id == id }?.startTime
        default: start = nil
        }
        guard let start, liesOnWebcam(startingAt: start) else { return false }
        guard case .annotation(let id) = selection, let drawing = annotationCache[id],
              drawing.bases.allSatisfy(\.isCover), drawing.layers.allSatisfy(\.isCover) else { return true }
        return cameraLayouts.state(at: time) == .settled(.fullScreen)
    }

    /// Whether what starts at a source time lies on the webcam instead of the
    /// recording (`VideoSceneSnapshot.liesOnWebcam`).
    func liesOnWebcam(startingAt time: Double) -> Bool {
        guard cameraAsset != nil, !document.project.cameraLayouts.isEmpty else { return false }
        return cameraLayouts.look(at: time) == .fullScreen
    }

    private var cameraLayouts: CameraLayoutPath { CameraLayoutPath(project: document.project, camera: cameraTime?.range) }

    private func matte(for project: VideoProject, options: Options) -> CameraMatte? {
        let camera = project.look.camera
        guard camera.background != .original, camera.show || !project.cameraLayouts.isEmpty else { return nil }
        if let cameraMatte { return cameraMatte }
        // Most of one frame: longer, and the preview would stutter.
        let patience = min(0.03, max(0.008, document.frameDuration.seconds * 0.8))
        let matte = CameraMatte(mode: options.exactPointer ? .exact : .preview(patience: patience),
                                segmenter: Self.cameraSegmenter())
        matte.onLateMask(onLateCameraMask)
        cameraMatte = matte
        return matte
    }

    /// Media overlays placed and timed like text boxes, but on the
    /// composition clock (see `VideoOverlayLayer`). A video overlay needs a
    /// placement from `VideoCompositionBuilder` (absent when it was cut out,
    /// past the trim, its media was unreadable, or this is the source-only
    /// preview path); a still image only needs `compStart`, found here from
    /// the same `timeMap` the compositor uses the other direction. Either
    /// kind missing its mapping is simply left out — never fails the scene.
    private func overlayLayers(project: VideoProject, timeMap: [EffectsCompositionInstruction.TimeMapEntry],
                               overlayPlacements: [UUID: VideoCompositionBuilder.OverlayPlacement],
                               underWay: [UUID: Double]) -> [VideoOverlayLayer] {
        var liveImages = Set<String>()
        var result: [VideoOverlayLayer] = []
        for segment in project.overlays {
            switch segment.kind {
            case .video:
                guard let placement = overlayPlacements[segment.id],
                      let track = overlayAssets[segment.id]?.asset.tracks(withMediaType: .video).first,
                      let upright = VideoRenderGeometry.layout(sourceSize: track.naturalSize,
                                                               preferredTransform: track.preferredTransform)
                else { continue }
                result.append(VideoOverlayLayer(id: segment.id, trackID: placement.trackID, stillImage: nil,
                    uprightTransform: upright.coreImageTransform, rect: segment.rect, compStart: placement.compStart,
                    duration: segment.duration, opacity: segment.opacity, fadeIn: segment.fadeIn, fadeOut: segment.fadeOut,
                    rotation: segment.rotation, keyframes: segment.keyframes, startTime: segment.startTime))
            case .image:
                guard let compStart = underWay[segment.id] ?? VideoCompositionBuilder.compositionTime(forSource: segment.startTime, timeMap: timeMap,
                                                                                                      afterInserts: true),
                      let url = document.overlayURL(for: segment) else { continue }
                liveImages.insert(segment.fileName)
                let image: CIImage
                if let cached = overlayImageCache[segment.fileName] {
                    image = cached
                } else {
                    // Once, on the main actor like the background picture.
                    guard let loaded = VideoStillImage.load(url).map(CIImage.init(cgImage:)) else { continue }
                    overlayImageCache[segment.fileName] = loaded
                    image = loaded
                }
                result.append(VideoOverlayLayer(id: segment.id, trackID: nil, stillImage: image,
                    uprightTransform: .identity, rect: segment.rect, compStart: compStart, duration: segment.duration,
                    opacity: segment.opacity, fadeIn: segment.fadeIn, fadeOut: segment.fadeOut, rotation: segment.rotation,
                    keyframes: segment.keyframes, startTime: segment.startTime))
            }
        }
        for key in Array(overlayImageCache.keys) where !liveImages.contains(key) { overlayImageCache.removeValue(forKey: key) }
        return result
    }

    /// Whether the project has at least one video-kind overlay — these need
    /// their own composition track, so their presence forces the
    /// processed-composition path even with no cuts/speed/freezes/camera.
    static func hasVideoOverlays(project: VideoProject) -> Bool {
        project.overlays.contains { $0.kind == .video }
    }

    /// How many times sharper than its place on the canvas a text or drawing
    /// is rasterized, when the camera magnifies it by up to `zoom`. In steps,
    /// so dragging a zoom's level doesn't redraw it at every tick, and never
    /// past the render ceiling.
    static func rasterScale(zoom: CGFloat, size: CGSize) -> CGFloat {
        let wanted = [1, 1.5, 2, 3, 4].first { $0 >= zoom - 0.01 } ?? 4
        let limit = VideoSceneGeometry.maxDimension / max(size.width, size.height, 1)
        return max(1, min(wanted, limit))
    }

    /// Text boxes rasterized at the largest pixel size they are shown at
    /// (cached per spec).
    func textSnapshots(project: VideoProject, layout: VideoSceneLayout,
                       hidden: UUID?, camera: CameraPath = .empty) -> [EffectsCompositionInstruction.TextSnapshot] {
        var result: [EffectsCompositionInstruction.TextSnapshot] = []
        var live = Set<UUID>()
        for segment in project.texts where segment.endTime > segment.startTime && segment.id != hidden {
            let rect = layout.canvasRect(forContent: segment.rect)
            // On a filled canvas a zoom doesn't enlarge it.
            let zoom = layout.fill == nil ? camera.maximumZoom(from: segment.startTime, to: segment.endTime) : 1
            let sharpness = Self.rasterScale(zoom: zoom, size: rect.size)
            let spec = VideoTextRasterizer.spec(for: segment, pixelWidth: max(2, Int((rect.width * sharpness).rounded())),
                                                pixelHeight: max(2, Int((rect.height * sharpness).rounded())),
                                                renderHeight: max(2, Int((layout.textReference * sharpness).rounded())),
                                                wraps: layout.fill != nil)
            live.insert(segment.id)
            let image: CIImage
            if let cached = textCache[segment.id], cached.spec == spec {
                image = cached.image
            } else {
                guard let cg = VideoTextRasterizer.render(spec) else { continue }
                image = CIImage(cgImage: cg)
                textCache[segment.id] = (spec, image)
            }
            result.append(.init(id: segment.id, startTime: segment.startTime, endTime: segment.endTime,
                                rect: segment.rect, fadeIn: segment.fadeIn, fadeOut: segment.fadeOut, image: image))
        }
        for key in Array(textCache.keys) where !live.contains(key) { textCache.removeValue(forKey: key) }
        return result
    }

    /// Timed screenshot-style annotation overlays (`VideoAnnotationSegment`),
    /// rasterized once per segment and cached like text boxes, then expanded
    /// into one `AnnotationLayerSnapshot` per animated layer: the full-frame
    /// images of its censors and spotlights (rect = full
    /// content — the `highlight` tool needs to dim the whole frame) first,
    /// then each cropped per-annotation layer in drawing order so entrance
    /// stagger and z-order match what was drawn.
    func annotationLayers(project: VideoProject, layout: VideoSceneLayout,
                         hidden: UUID?, camera: CameraPath = .empty) -> [EffectsCompositionInstruction.AnnotationLayerSnapshot] {
        var result: [EffectsCompositionInstruction.AnnotationLayerSnapshot] = []
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let pixelRect = layout.canvasRect(forContent: full)
        // Guard against pathological sizes: a very tight crop (down to
        // VideoProjectLimits' 5% minimum) blows the *full, uncropped*
        // content rect up far past the canvas. Cap each side at the render
        // ceiling used everywhere else in the pipeline
        // (`VideoSceneGeometry.maxDimension`) instead of attempting a
        // multi-gigabyte CGContext; only that extreme-crop edge case loses
        // sharpness.
        let cap = max(VideoSceneGeometry.maxDimension, layout.canvasSize.width, layout.canvasSize.height)
        let drawings = project.annotations.filter { $0.endTime > $0.startTime && $0.id != hidden && !$0.annotationData.isEmpty }
        let live = Set(drawings.map(\.id))
        for key in Array(annotationCache.keys) where !live.contains(key) { annotationCache.removeValue(forKey: key) }
        func rasterize(_ segment: VideoAnnotationSegment, hiding places: [VideoAnnotationRasterizer.HiddenPlace]) {
            // Enlarged by the camera, by hand on the stage, or by a keyframe.
            let own = max(segment.scale, segment.keyframes.map(\.value.scale).max() ?? segment.scale, 1)
            let sharpness = Self.rasterScale(
                zoom: camera.maximumZoom(from: segment.startTime, to: segment.endTime) * CGFloat(own), size: pixelRect.size)
            let pixelSize = CGSize(width: min(cap, max(2, (pixelRect.width * sharpness).rounded())),
                                   height: min(cap, max(2, (pixelRect.height * sharpness).rounded())))
            let spec = VideoAnnotationRasterizer.spec(for: segment, pixelSize: pixelSize, hidden: places)
            guard annotationCache[segment.id]?.spec != spec else { return }
            guard let rendered = VideoAnnotationRasterizer.render(segment, spec) else {
                annotationCache.removeValue(forKey: segment.id)
                return
            }
            let bases = rendered.bases.map { (image: CIImage(cgImage: $0.image), isCover: $0.isCover) }
            let layers = rendered.layers.map {
                AnnotationLayerCache(image: CIImage(cgImage: $0.image), rect: $0.contentRect, reveal: $0.reveal, isCover: $0.isCover)
            }
            let pivot = rendered.pivot ?? CGPoint(x: 0.5, y: 0.5)
            annotationCache[segment.id] = AnnotationCacheEntry(spec: spec, bases: bases, layers: layers, pivot: pivot,
                                                               magnified: rendered.magnified, hides: rendered.hides)
        }
        for segment in drawings { rasterize(segment, hiding: annotationCache[segment.id]?.spec.hidden ?? []) }
        // What each of them hides is known now, and a loupe in another may show it.
        for segment in drawings { rasterize(segment, hiding: hiddenPlaces(in: segment, of: project)) }
        for segment in drawings {
            guard let entry = annotationCache[segment.id] else { continue }
            let coversFrom = coverStart(segment.startTime)
            for base in entry.bases {
                result.append(.init(segmentID: segment.id, startTime: segment.startTime, endTime: segment.endTime,
                                    rect: full, image: base.image, layerIndex: 0, fadeIn: segment.fadeIn, fadeOut: segment.fadeOut,
                                    entrance: segment.entrance == .none ? .none : .fade, exit: segment.exit == .none ? .none : .fade,
                                    stagger: 0, reveal: nil,
                                    pivot: entry.pivot, offset: segment.offset, scale: segment.scale, rotation: segment.rotation,
                                    keyframes: segment.keyframes, isCover: base.isCover, coversFrom: coversFrom))
            }
            for (index, layer) in entry.layers.enumerated() {
                result.append(.init(segmentID: segment.id, startTime: segment.startTime, endTime: segment.endTime,
                                    rect: layer.rect, image: layer.image, layerIndex: index,
                                    fadeIn: segment.fadeIn, fadeOut: segment.fadeOut,
                                    entrance: segment.entrance, exit: segment.exit, stagger: segment.stagger,
                                    reveal: layer.reveal,
                                    pivot: entry.pivot, offset: segment.offset, scale: segment.scale, rotation: segment.rotation,
                                    keyframes: segment.keyframes, isCover: layer.isCover, coversFrom: coversFrom))
            }
        }
        return result
    }

    private func censorSnapshots(_ project: VideoProject) -> [VideoCensorSnapshot] {
        VideoCensorSnapshot.ordered(project.censors.filter { $0.endTime > $0.startTime }.map {
            VideoCensorSnapshot($0, shownFrom: coverStart($0.startTime))
        })
    }

    /// When a cover that starts at `time` is first there: with the frame that is up
    /// then. The playhead or a dragged edge is often in the middle of a frame, and
    /// the file would show what the cover hides for the rest of it, too short to
    /// notice when looking through the video. A frame that has been up for longer
    /// can be seen by everyone, so there the cover starts where it was put.
    private func coverStart(_ time: Double) -> Double {
        if let known = coverStarts[time] { return known }
        // A drag asks for many.
        if coverStarts.count > 1_000 { coverStarts.removeAll() }
        let shown = document.asset.tracks(withMediaType: .video).first.flatMap {
            try? VideoCompositionBuilder.frameRange(at: CMTime(seconds: time, preferredTimescale: 1_000_000_000), in: $0,
                                                    fallbackDuration: document.frameDuration)
        }?.start.seconds ?? time
        let start = time - shown <= Self.longestUnnoticed ? min(shown, time) : time
        coverStarts[time] = start
        return start
    }

    /// What something else in the video hides of what the drawing's loupes show, where
    /// it was when their pictures were taken: a page may have scrolled since.
    private func hiddenPlaces(in segment: VideoAnnotationSegment, of project: VideoProject) -> [VideoAnnotationRasterizer.HiddenPlace] {
        typealias HiddenPlace = VideoAnnotationRasterizer.HiddenPlace
        guard let magnified = annotationCache[segment.id]?.magnified, !magnified.isEmpty else { return [] }
        let taken = segment.pictureTime ?? segment.startTime
        /// The time of the pictures, or the closest to it at which a cover is there. Nil
        /// for one that isn't there then nor while the drawing shows.
        func moment(from start: Double, to end: Double) -> Double? {
            guard start < segment.endTime && end > segment.startTime || start <= taken && taken <= end else { return nil }
            return min(max(taken, start), end)
        }
        var places = project.censors.compactMap { censor in
            moment(from: censor.startTime, to: censor.endTime).map { HiddenPlace(rect: censor.place(at: $0), color: censor.style == .solid ? .black : nil) }
        }
        for drawing in project.annotations where drawing.id != segment.id {
            guard let entry = annotationCache[drawing.id], let time = moment(from: drawing.startTime, to: drawing.endTime) else { continue }
            places += entry.hides.map { HiddenPlace(rect: drawing.place(of: $0.rect, about: entry.pivot, at: time), color: $0.color) }
        }
        return places.filter { place in magnified.contains { $0.intersects(place.rect) } }
    }

    /// The drawing's pivot (center of the union of its layers' tight content
    /// bounds) and that same union rect, both content-normalized — what the
    /// stage needs to draw/hit-test the annotation's transform handles
    /// without re-rasterizing. Reads the cache `annotationLayers(project:layout:hidden:)`
    /// already populated for this frame; `nil` before the segment has ever
    /// rendered (in practice, always populated once selected — selecting an
    /// annotation seeks to a frame where it's visible).
    func annotationBounds(segmentID: UUID) -> (pivot: CGPoint, contentRect: CGRect)? {
        guard let entry = annotationCache[segmentID] else { return nil }
        let rects = entry.layers.map(\.rect)
        guard let union = rects.dropFirst().reduce(rects.first, { $0?.union($1) }) else { return nil }
        return (entry.pivot, union)
    }

    /// Timeline duration after cuts, speed, freezes and inserts within the trim.
    static func outputDuration(project: VideoProject) -> Double {
        VideoSpeeds.totalCompositionDuration(pieces(project: project, from: project.trimStart, to: project.trimEnd))
    }
}

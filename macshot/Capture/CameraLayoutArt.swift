import CoreGraphics
import CoreImage

extension CameraLook {
    init(_ segment: VideoCameraLayoutSegment) {
        switch segment.layout {
        case .fullScreen: self = .fullScreen
        case .sideBySide: self = .sideBySide(leads: segment.side == .leading, split: CGFloat(segment.split))
        case .hidden: self = .hidden
        }
    }
}

extension CameraLayoutPath {
    /// - Parameter camera: Source seconds with a camera picture.
    init(project: VideoProject, camera: ClosedRange<Double>?) {
        self.init(segments: project.cameraLayouts.map {
                      Segment(start: $0.startTime, end: $0.endTime, look: CameraLook($0), transition: $0.transition)
                  },
                  rest: project.look.camera.show ? .bubble : .hidden,
                  cuts: project.cuts.filter { $0.endTime > $0.startTime }.map { $0.startTime...$0.endTime },
                  trim: min(project.trimStart, project.trimEnd)...max(project.trimStart, project.trimEnd), camera: camera)
    }
}

/// The frame's shadow, border and background for pictures a camera layout
/// moves. Everything is drawn by `VideoSceneArtCache`, so whatever a frame
/// looks like, a moved recording looks the same; each picture has a cache of
/// its own, so dragging one setting redraws only what depends on it.
@MainActor
final class CameraLayoutArt {
    private let backdrop = VideoSceneArtCache()
    private let framed = VideoSceneArtCache(hidesCaster: true)
    private var tiles: [CameraLook: (recording: VideoSceneArtCache, camera: VideoSceneArtCache)] = [:]

    /// `nil` for a project without camera layouts.
    /// - Parameter transparent: Leaves the background out and keeps the shadows.
    func layouts(path: CameraLayoutPath, layout: VideoSceneLayout, look: VideoLook, directory: URL?,
                 transparent: Bool = false) -> CameraLayouts? {
        let looks = path.looks.filter(\.isSideBySide)
        tiles = tiles.filter { looks.contains($0.key) }
        guard !path.isEmpty else { return nil }
        let movesRecording = !looks.isEmpty
        var stage: CIImage?
        if !transparent, movesRecording || look.camera.background == .remove {
            // Depends on the background alone: other frame settings don't redraw it.
            var plain = VideoFrameStyle()
            plain.enabled = look.frame.enabled
            plain.aspect = look.frame.aspect
            plain.background = look.frame.background
            plain.shadow = 0
            plain.padding = 0
            plain.cornerRadius = 0
            stage = backdrop.art(layout: Self.layout(layout, videoRect: CGRect(origin: .zero, size: layout.canvasSize), radius: 0),
                                 frame: plain, directory: directory).background
        }
        var sideBySide: [CameraLook: CameraLayouts.Tiles] = [:]
        for case let .sideBySide(leads, split) in looks {
            let key = CameraLook.sideBySide(leads: leads, split: split)
            let caches = tiles[key] ?? (VideoSceneArtCache(hidesCaster: true), VideoSceneArtCache(hidesCaster: true))
            tiles[key] = caches
            let geometry = CameraStage.tiles(layout: layout, leads: leads, split: split)
            sideBySide[key] = .init(
                recording: Self.tile(at: geometry.recording, radius: geometry.radius, layout: layout, frame: look.frame,
                                     cache: caches.recording, transparent: transparent),
                camera: Self.tile(at: geometry.camera, radius: geometry.radius, layout: layout, frame: look.frame,
                                  cache: caches.camera, transparent: transparent))
        }
        let usual = movesRecording
            ? Self.tile(at: layout.videoRect, radius: layout.cornerRadius, layout: layout, frame: look.frame, cache: framed,
                        transparent: transparent)
            : .init(rect: layout.videoRect, radius: layout.cornerRadius, shade: nil, border: nil)
        return CameraLayouts(path: path, backdrop: stage, framed: usual, sideBySide: sideBySide, isTransparent: transparent)
    }

    private static func layout(_ layout: VideoSceneLayout, videoRect: CGRect, radius: CGFloat) -> VideoSceneLayout {
        VideoSceneLayout(contentSize: layout.contentSize, crop: layout.crop, canvasSize: layout.canvasSize,
                         videoRect: videoRect, cornerRadius: radius,
                         // Two pictures side by side can leave some of it free, on a canvas
                         // that the recording fills otherwise.
                         drawsBackground: layout.drawsBackground || layout.fill != nil)
    }

    /// The frame around one picture, on white or on nothing.
    private static func tile(at rect: CGRect, radius: CGFloat, layout: VideoSceneLayout, frame: VideoFrameStyle,
                             cache: VideoSceneArtCache, transparent: Bool) -> CameraLayouts.Tile {
        guard frame.enabled, layout.fill == nil else { return .init(rect: rect, radius: radius, shade: nil, border: nil) }
        var white = frame
        white.background = VideoBackgroundStyle()
        white.background.kind = .color
        white.background.color = .white
        white.background.blur = 0
        let art = cache.art(layout: Self.layout(layout, videoRect: rect, radius: radius), frame: white, directory: nil,
                            transparent: transparent)
        return .init(rect: rect, radius: radius, shade: frame.shadow > 0.001 ? art.background : nil, border: art.foreground)
    }
}

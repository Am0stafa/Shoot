import Foundation
import CoreGraphics

// MARK: - Look settings (persisted per project; last used values seed new projects)

/// Straight RGBA in 0…1, sRGB.
nonisolated struct VideoRGBA: Codable, Equatable, Hashable, Sendable {
    var r: Double, g: Double, b: Double, a: Double
    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    static let white = VideoRGBA(1, 1, 1)
    static let black = VideoRGBA(0, 0, 0)
    static let clickDefault = VideoRGBA(1, 1, 1, 0.9)

    private enum CodingKeys: String, CodingKey { case r, g, b, a }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func channel(_ key: CodingKeys, _ fallback: Double) -> Double {
            let value = c.decode(key, or: fallback)
            return value.isFinite ? min(1, max(0, value)) : fallback
        }
        r = channel(.r, 0); g = channel(.g, 0); b = channel(.b, 0); a = channel(.a, 1)
    }
}

nonisolated enum VideoAspectRatio: String, Codable, CaseIterable, Sendable {
    case auto, wide16x9, vertical9x16, square, classic4x3, portrait3x4, portrait4x5, wide16x10

    /// Width ÷ height, or nil to follow the (cropped) recording.
    var ratio: CGFloat? {
        switch self {
        case .auto: return nil
        case .wide16x9: return 16.0 / 9.0
        case .vertical9x16: return 9.0 / 16.0
        case .square: return 1
        case .classic4x3: return 4.0 / 3.0
        case .portrait3x4: return 3.0 / 4.0
        case .portrait4x5: return 4.0 / 5.0
        case .wide16x10: return 16.0 / 10.0
        }
    }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .wide16x9: return "16:9"
        case .vertical9x16: return "9:16"
        case .square: return "1:1"
        case .classic4x3: return "4:3"
        case .portrait3x4: return "3:4"
        case .portrait4x5: return "4:5"
        case .wide16x10: return "16:10"
        }
    }
}

nonisolated struct VideoBackgroundStyle: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case gradient, color, image, wallpaper }
    var kind: Kind = .gradient
    /// Stable gradient identity ("mesh-3" or "linear-7") so a project written
    /// on macOS 15 (with mesh styles) still resolves sensibly on macOS 14.
    /// `VideoCustomGradient.id` stands for `customGradient`.
    var gradientID: String = "linear-0"
    var color: VideoRGBA = VideoRGBA(0.11, 0.11, 0.13)
    /// Custom image copied into the project folder (file name only), or an
    /// absolute path to a system wallpaper.
    var imageName: String?
    /// 0…1, scaled to a radius relative to the canvas.
    var blur: Double = 0
    /// The user's own gradient; kept while another background is shown.
    var customGradient: VideoCustomGradient?

    init() {}

    private enum CodingKeys: String, CodingKey { case kind, gradientID, color, imageName, blur, customGradient }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = c.decode(.kind, or: .gradient)
        gradientID = c.decode(.gradientID, or: "linear-0")
        color = c.decode(.color, or: VideoRGBA(0.11, 0.11, 0.13))
        imageName = c.decodeOptional(.imageName)
        blur = VideoProjectLimits.unit(c.decode(.blur, or: 0))
        customGradient = c.decodeOptional(.customGradient)
    }

    /// The custom gradient when it is the background being shown.
    var shownCustomGradient: VideoCustomGradient? {
        kind == .gradient && gradientID == VideoCustomGradient.id ? customGradient : nil
    }
}

nonisolated struct VideoFrameStyle: Codable, Equatable, Sendable {
    /// Background, padding, rounded corners and shadow around the recording.
    var enabled = false
    var background = VideoBackgroundStyle()
    var aspect: VideoAspectRatio = .auto
    /// Margin around the recording as a fraction of its shorter side.
    var padding: Double = 0.08
    /// Corner radius in points at a 1080-pixel reference height.
    var cornerRadius: Double = 14
    /// 0…1 shadow strength.
    var shadow: Double = 0.6
    /// Hairline light border that gives dark recordings an edge.
    var border = false
    /// Space on each side when the four differ; nil gives every side `padding`.
    var paddingSides: VideoFramePadding?
    /// Reach of the shadow; 1 is the standard one.
    var shadowSize: Double = 1
    /// Width of `border` in points at a 1080-pixel reference height.
    var borderWidth: Double = 1.5
    var borderColor: VideoRGBA = VideoFrameStyle.standardBorderColor
    /// On a canvas of another shape, the recording fills it and only a window of
    /// it shows (`VideoFillWindow`), instead of all of it on the background.
    var fillsCanvas = false
    /// That window goes where the pointer goes.
    var followsPointer = true
    /// Where it stays when it doesn't, or without a pointer to follow: 0 is the
    /// recording's left or top end, 1 the right or bottom one.
    var windowPosition = CGPoint(x: 0.5, y: 0.5)

    static let paddingRange: ClosedRange<Double> = 0...0.35
    static let radiusRange: ClosedRange<Double> = 0...64
    static let shadowSizeRange: ClosedRange<Double> = 0.2...2.5
    static let borderWidthRange: ClosedRange<Double> = 0.5...16
    static let standardBorderColor = VideoRGBA(1, 1, 1, 0.22)

    init() {}

    /// The frame (background) is visible when enabled, and also whenever a
    /// fixed aspect ratio adds space around the recording.
    var drawsBackground: Bool { enabled || aspect != .auto }

    /// Like `padding`, the sides count only while the frame is on.
    var activePaddingSides: VideoFramePadding? { enabled ? paddingSides : nil }

    private enum CodingKeys: String, CodingKey {
        case enabled, background, aspect, padding, cornerRadius, shadow, border
        case paddingSides, shadowSize, borderWidth, borderColor
        case fillsCanvas, followsPointer, windowPosition
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.decode(.enabled, or: false)
        background = c.decode(.background, or: VideoBackgroundStyle())
        aspect = c.decode(.aspect, or: .auto)
        padding = VideoProjectLimits.clamp(c.decode(.padding, or: 0.08), Self.paddingRange, 0.08)
        cornerRadius = VideoProjectLimits.clamp(c.decode(.cornerRadius, or: 14), Self.radiusRange, 14)
        shadow = VideoProjectLimits.unit(c.decode(.shadow, or: 0.6))
        border = c.decode(.border, or: false)
        paddingSides = c.decodeOptional(.paddingSides)
        shadowSize = VideoProjectLimits.clamp(c.decode(.shadowSize, or: 1), Self.shadowSizeRange, 1)
        borderWidth = VideoProjectLimits.clamp(c.decode(.borderWidth, or: 1.5), Self.borderWidthRange, 1.5)
        borderColor = c.decode(.borderColor, or: Self.standardBorderColor)
        fillsCanvas = c.decode(.fillsCanvas, or: false)
        followsPointer = c.decode(.followsPointer, or: true)
        let position = c.decode(.windowPosition, or: CGPoint(x: 0.5, y: 0.5))
        windowPosition = CGPoint(x: VideoProjectLimits.clamp(position.x, 0...1, 0.5),
                                 y: VideoProjectLimits.clamp(position.y, 0...1, 0.5))
    }
}

nonisolated struct VideoCursorStyle: Codable, Equatable, Sendable {
    enum Appearance: String, Codable, CaseIterable, Sendable { case system, dot, ring }
    enum ClickEffect: String, Codable, CaseIterable, Sendable { case none, ripple, spotlight, ring, pulse }

    var show = true
    var appearance: Appearance = .system
    /// Size multiplier relative to the real pointer.
    var size: Double = 1.4
    /// 0 = raw movement, 1 = very floaty.
    var smoothing: Double = 0.5
    var hideWhenIdle = false
    var idleDelay: Double = 2.0
    var hideWhileTyping = false
    var clickEffect: ClickEffect = .ripple
    var clickColor: VideoRGBA = .clickDefault
    var pressBounce = true
    /// 0…1 motion blur on fast pointer movement.
    var motionBlur: Double = 0.35
    /// Glide back to the starting position at the end (seamless GIF loops).
    var loopToStart = false
    /// 0…1: the pointer tilts in the direction it moves, like a real hand.
    var sway: Double = 0
    /// Click effect: diameter multiplier, strength and seconds.
    var clickSize: Double = 1
    var clickOpacity: Double = 1
    var clickDuration: Double = CursorClickEffect.duration
    /// Color of right clicks; nil shows them like left clicks.
    var rightClickColor: VideoRGBA?
    /// The pointer and its clicks keep their size on screen while the camera
    /// zooms in, instead of growing with the recording.
    var keepsSizeWhenZooming = false

    static let sizeRange: ClosedRange<Double> = 0.5...4
    static let clickSizeRange: ClosedRange<Double> = 0.4...2.5
    static let clickOpacityRange: ClosedRange<Double> = 0.1...1
    static let clickDurationRange: ClosedRange<Double> = 0.2...1.5

    init() {}

    private enum CodingKeys: String, CodingKey {
        case show, appearance, size, smoothing, hideWhenIdle, idleDelay, hideWhileTyping
        case clickEffect, clickColor, pressBounce, motionBlur, loopToStart, sway
        case clickSize, clickOpacity, clickDuration, rightClickColor, keepsSizeWhenZooming
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        show = c.decode(.show, or: true)
        appearance = c.decode(.appearance, or: .system)
        size = VideoProjectLimits.clamp(c.decode(.size, or: 1.4), Self.sizeRange, 1.4)
        smoothing = VideoProjectLimits.unit(c.decode(.smoothing, or: 0.5))
        hideWhenIdle = c.decode(.hideWhenIdle, or: false)
        idleDelay = VideoProjectLimits.clamp(c.decode(.idleDelay, or: 2), 0.5...10, 2)
        hideWhileTyping = c.decode(.hideWhileTyping, or: false)
        clickEffect = c.decode(.clickEffect, or: .ripple)
        clickColor = c.decode(.clickColor, or: .clickDefault)
        pressBounce = c.decode(.pressBounce, or: true)
        motionBlur = VideoProjectLimits.unit(c.decode(.motionBlur, or: 0.35))
        loopToStart = c.decode(.loopToStart, or: false)
        sway = VideoProjectLimits.unit(c.decode(.sway, or: 0))
        clickSize = VideoProjectLimits.clamp(c.decode(.clickSize, or: 1), Self.clickSizeRange, 1)
        clickOpacity = VideoProjectLimits.clamp(c.decode(.clickOpacity, or: 1), Self.clickOpacityRange, 1)
        clickDuration = VideoProjectLimits.clamp(c.decode(.clickDuration, or: CursorClickEffect.duration),
                                                 Self.clickDurationRange, CursorClickEffect.duration)
        rightClickColor = c.decodeOptional(.rightClickColor)
        keepsSizeWhenZooming = c.decode(.keepsSizeWhenZooming, or: false)
    }
}

nonisolated struct VideoZoomStyle: Codable, Equatable, Sendable {
    enum Transition: String, Codable, CaseIterable, Sendable {
        case gentle, smooth, snappy
        /// Ramp duration (seconds) applied to new zooms.
        var duration: Double {
            switch self {
            case .gentle: return 1.2
            case .smooth: return 0.85
            case .snappy: return 0.5
            }
        }
    }

    var defaultLevel: Double = 1.8
    var transition: Transition = .smooth
    /// Pan directly between zooms separated by a short gap instead of
    /// zooming out and back in.
    var connectZooms = true
    /// 0…1 motion blur while the camera moves.
    var motionBlur: Double = 0.5
    /// How far the pointer may drift from the center before a following
    /// zoom recenters, as a fraction of the visible half-width.
    var followDeadZone: Double = 0.45

    static let connectGap: Double = 1.2

    init() {}

    private enum CodingKeys: String, CodingKey { case defaultLevel, transition, connectZooms, motionBlur, followDeadZone }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultLevel = VideoProjectLimits.clamp(c.decode(.defaultLevel, or: 1.8), 1.2...5.0, 1.8)
        transition = c.decode(.transition, or: .smooth)
        connectZooms = c.decode(.connectZooms, or: true)
        motionBlur = VideoProjectLimits.unit(c.decode(.motionBlur, or: 0.5))
        followDeadZone = VideoProjectLimits.clamp(c.decode(.followDeadZone, or: 0.45), 0.1...0.9, 0.45)
    }
}

nonisolated enum VideoOverlayPosition: String, Codable, CaseIterable, Sendable {
    case topLeft, topCenter, topRight, middleLeft, center, middleRight, bottomLeft, bottomCenter, bottomRight

    /// Normalized anchor (top-left origin).
    var anchor: CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: 0, y: 0)
        case .topCenter: return CGPoint(x: 0.5, y: 0)
        case .topRight: return CGPoint(x: 1, y: 0)
        case .middleLeft: return CGPoint(x: 0, y: 0.5)
        case .center: return CGPoint(x: 0.5, y: 0.5)
        case .middleRight: return CGPoint(x: 1, y: 0.5)
        case .bottomLeft: return CGPoint(x: 0, y: 1)
        case .bottomCenter: return CGPoint(x: 0.5, y: 1)
        case .bottomRight: return CGPoint(x: 1, y: 1)
        }
    }
}

nonisolated struct VideoKeystrokeStyle: Codable, Equatable, Sendable {
    var show = true
    var shortcutsOnly = false
    var position: VideoOverlayPosition = .bottomCenter
    /// Size multiplier.
    var size: Double = 1
    var lightAppearance = false

    init() {}

    private enum CodingKeys: String, CodingKey { case show, shortcutsOnly, position, size, lightAppearance }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        show = c.decode(.show, or: true)
        shortcutsOnly = c.decode(.shortcutsOnly, or: false)
        position = c.decode(.position, or: .bottomCenter)
        size = VideoProjectLimits.clamp(c.decode(.size, or: 1), 0.5...2.5, 1)
        lightAppearance = c.decode(.lightAppearance, or: false)
    }

    /// Starts a new take's keystrokes no more revealing than they were
    /// recorded. A Shortcuts Only take starts with shortcuts only: it holds
    /// no typing, and its bare Return and arrow presses stay hidden too.
    /// Every other take keeps the remembered (or default) choice, which only
    /// ever hides more: a remembered "Shortcuts only" keeps the typing of an
    /// All Keystrokes take, or of a take from an older build, out of the
    /// preview and every export until the user turns it off.
    mutating func adopt(recordedMode: CursorTelemetry.KeystrokeMode?) {
        if recordedMode == .shortcutsOnly { shortcutsOnly = true }
    }
}

nonisolated struct VideoCameraStyle: Codable, Equatable, Sendable {
    enum Shape: String, Codable, CaseIterable, Sendable { case circle, roundedSquare, roundedRect, vertical }

    var show = true
    var shape: Shape = .circle
    /// Diameter / height as a fraction of the canvas's shorter side.
    var size: Double = 0.24
    var position: VideoOverlayPosition = .bottomRight
    var mirror = true
    var shrinkOnZoom = true
    var shadow = true
    /// Replays where the bubble was during recording, including moves and
    /// resizes made while recording, instead of `position` and `size`.
    /// Only takes with a recorded placement track use it.
    var followsRecording = false

    /// What happens to the room behind the person (Vision, on this Mac).
    enum Background: String, Codable, CaseIterable, Sendable { case original, blur, remove }

    static let sizeRange: ClosedRange<Double> = 0.08...0.6
    static let zoomRange: ClosedRange<Double> = 1...4
    static let borderRange: ClosedRange<Double> = 0...24

    /// Where the bubble was put by hand on the preview: 0 touches the
    /// canvas's left or top edge, 1 the right or bottom one, so it stays
    /// inside at any size and aspect ratio. `nil` uses `position`.
    var spot: CGPoint?
    /// How close the picture is shown inside the bubble, and which part of
    /// it: 0 shows the picture's own left or top edge, 1 the right or bottom
    /// one, before it is mirrored. Zooming in leaves that point in place.
    var zoom: Double = 1
    var focus = CGPoint(x: 0.5, y: 0.5)
    var background: Background = .original
    /// 0…1 strength of the background blur.
    var blur: Double = 0.5
    /// Border width at a 1080-pixel reference height. 0 leaves the thin
    /// light rim that keeps the bubble readable on dark content.
    var borderWidth: Double = 0
    var borderColor: VideoRGBA = .white

    init() {}

    private enum CodingKeys: String, CodingKey {
        case show, shape, size, position, mirror, shrinkOnZoom, shadow, followsRecording
        case spot
        case zoom
        case focus
        case background
        case blur
        case borderWidth
        case borderColor
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        show = c.decode(.show, or: true)
        shape = c.decode(.shape, or: .circle)
        size = VideoProjectLimits.clamp(c.decode(.size, or: 0.24), 0.08...0.6, 0.24)
        position = c.decode(.position, or: .bottomRight)
        mirror = c.decode(.mirror, or: true)
        shrinkOnZoom = c.decode(.shrinkOnZoom, or: true)
        shadow = c.decode(.shadow, or: true)
        followsRecording = c.decode(.followsRecording, or: false)
        spot = c.decodeOptional(.spot).map(Self.unitPoint)
        zoom = VideoProjectLimits.clamp(c.decode(.zoom, or: 1), Self.zoomRange, 1)
        focus = Self.unitPoint(c.decode(.focus, or: CGPoint(x: 0.5, y: 0.5)))
        background = c.decode(.background, or: .original)
        blur = VideoProjectLimits.unit(c.decode(.blur, or: 0.5))
        borderWidth = VideoProjectLimits.clamp(c.decode(.borderWidth, or: 0), Self.borderRange, 0)
        borderColor = c.decode(.borderColor, or: .white)
    }

    private static func unitPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: VideoProjectLimits.clamp(p.x, 0...1, 0.5), y: VideoProjectLimits.clamp(p.y, 0...1, 0.5))
    }
}

nonisolated struct VideoCaptionStyle: Codable, Equatable, Hashable, Sendable {
    var show = true
    /// Font size in points at a 1080-pixel reference height.
    var fontSize: Double = 44
    var position: VideoOverlayPosition = .bottomCenter
    var background = true
    /// Not used anymore: captions end where a reader would pause. Kept for
    /// older versions, which split by it.
    var maxWords = 7
    /// A font family, or `systemFont`. One that isn't installed on this Mac
    /// stays named here and is drawn with the system's font.
    var fontFamily = VideoCaptionStyle.systemFont
    var weight: VideoCaptionWeight = .semibold
    var color = VideoRGBA.white
    /// Of the box behind the text, when `background` is on.
    var boxColor = VideoRGBA(0, 0, 0, 0.62)
    /// How thick the line around the letters is, as a share of the font size.
    var outline = 0.0
    var outlineColor = VideoRGBA.black
    /// Moves the captions down from `position`, or up when negative, as a share
    /// of the canvas's height.
    var offset = 0.0
    /// Lines on screen at once: a longer caption goes on when its next words are
    /// said. 0 shows all of it.
    var maxLines = 0
    var letterCase: VideoCaptionCase = .asTyped
    var highlight: VideoCaptionHighlight = .none
    var highlightColor = VideoRGBA(1, 0.84, 0.04)

    init() {}

    private enum CodingKeys: String, CodingKey {
        case show, fontSize, position, background, maxWords
        case fontFamily, weight, color, boxColor, outline, outlineColor, offset, maxLines, letterCase, highlight, highlightColor
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        show = c.decode(.show, or: true)
        fontSize = VideoProjectLimits.clamp(c.decode(.fontSize, or: 44), 16...120, 44)
        position = c.decode(.position, or: .bottomCenter)
        background = c.decode(.background, or: true)
        maxWords = min(20, max(2, c.decode(.maxWords, or: 7)))
        let plain = VideoCaptionStyle()
        fontFamily = String(c.decode(.fontFamily, or: plain.fontFamily).prefix(200))
        weight = c.decode(.weight, or: plain.weight)
        color = c.decode(.color, or: plain.color)
        boxColor = c.decode(.boxColor, or: plain.boxColor)
        outline = VideoProjectLimits.clamp(c.decode(.outline, or: 0), 0...0.2, 0)
        outlineColor = c.decode(.outlineColor, or: plain.outlineColor)
        offset = VideoProjectLimits.clamp(c.decode(.offset, or: 0), -0.5...0.5, 0)
        maxLines = min(10, max(0, c.decode(.maxLines, or: 0)))
        letterCase = c.decode(.letterCase, or: plain.letterCase)
        highlight = c.decode(.highlight, or: plain.highlight)
        highlightColor = c.decode(.highlightColor, or: plain.highlightColor)
    }
}

nonisolated struct VideoCaptionSegment: Codable, Equatable, Sendable {
    var id = UUID()
    var startTime: Double
    var endTime: Double
    private(set) var text: String
    /// How long a freeze at `startTime` has held the picture when the caption
    /// appears. Nil in projects from before this was known: there a caption that
    /// starts on a frozen frame appears once the recording moves on.
    var startHeld: Double? = 0
    /// The same for when it goes.
    var endHeld = 0.0
    /// When its words are said. Empty when nobody knows, for example in an
    /// imported file.
    private(set) var words: [VideoCaptionWord] = []

    init(startTime: Double, endTime: Double, text: String, words: [VideoCaptionWord] = []) {
        self.startTime = startTime; self.endTime = endTime; self.text = text
        set(text, words: words)
    }

    var start: CaptionMoment {
        get { CaptionMoment(source: startTime, held: startHeld ?? 0) }
        set { startTime = newValue.source; startHeld = newValue.held }
    }
    var end: CaptionMoment {
        get { CaptionMoment(source: endTime, held: endHeld) }
        set { endTime = newValue.source; endHeld = newValue.held }
    }

    /// A text and its words change together: words point at characters.
    mutating func set(_ text: String, words: [VideoCaptionWord]) {
        self.text = text
        self.words = CaptionWords.valid(words, for: text)
    }

    private enum CodingKeys: String, CodingKey { case id, startTime, endTime, text, startHeld, endHeld, words }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decode(.id, or: UUID())
        startTime = c.decode(.startTime, or: 0)
        endTime = c.decode(.endTime, or: 0)
        text = c.decode(.text, or: "")
        startHeld = c.decodeOptional(.startHeld, as: Double.self).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        endHeld = VideoProjectLimits.clamp(c.decode(.endHeld, or: 0), 0...86_400, 0)
        words = CaptionWords.valid(CaptionWords.restored(c.decode(.words, or: ""), after: startTime), for: text)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startTime, forKey: .startTime)
        try c.encode(endTime, forKey: .endTime)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(startHeld, forKey: .startHeld)
        if endHeld != 0 { try c.encode(endHeld, forKey: .endHeld) }
        if !words.isEmpty { try c.encode(CaptionWords.stored(words, after: startTime), forKey: .words) }
    }
}

/// Everything about a project's appearance that carries over to the next
/// recording ("remember my look").
nonisolated struct VideoLook: Codable, Equatable, Sendable {
    var frame = VideoFrameStyle()
    var cursor = VideoCursorStyle()
    var zoom = VideoZoomStyle()
    var keystrokes = VideoKeystrokeStyle()
    var camera = VideoCameraStyle()
    var captions = VideoCaptionStyle()
    var soundEffects = VideoSoundEffectsStyle()

    init() {}

    private enum CodingKeys: String, CodingKey { case frame, cursor, zoom, keystrokes, camera, captions, soundEffects }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frame = c.decode(.frame, or: VideoFrameStyle())
        cursor = c.decode(.cursor, or: VideoCursorStyle())
        zoom = c.decode(.zoom, or: VideoZoomStyle())
        keystrokes = c.decode(.keystrokes, or: VideoKeystrokeStyle())
        camera = c.decode(.camera, or: VideoCameraStyle())
        captions = c.decode(.captions, or: VideoCaptionStyle())
        soundEffects = c.decode(.soundEffects, or: VideoSoundEffectsStyle())
    }

    static let defaultsKey = "videoEditorLook"

    /// First-run look for macshot recordings: a framed, zoom-ready scene.
    static var recordingDefault: VideoLook {
        var look = VideoLook()
        look.frame.enabled = true
        return look
    }

    static func remembered(defaults: UserDefaults = .standard) -> VideoLook? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(VideoLook.self, from: data)
    }

    func remember(defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

nonisolated enum VideoProjectLimits {
    static func unit(_ value: Double) -> Double { clamp(value, 0...1, 0) }
    static func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
    /// `rect` moved into the picture at its full size, as far as it fits. A text
    /// or a blur moved past an edge used to lose what reached over it.
    static func movedInside(_ rect: CGRect) -> CGRect {
        let width = min(1, rect.width), height = min(1, rect.height)
        return CGRect(x: min(max(0, rect.minX), 1 - width), y: min(max(0, rect.minY), 1 - height), width: width, height: height)
    }
    static func normalizedRect(_ rect: CGRect) -> CGRect {
        let values = [rect.minX, rect.minY, rect.width, rect.height]
        guard values.allSatisfy({ $0.isFinite }) else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let minSize: CGFloat = 0.05
        let x = min(1 - minSize, max(0, rect.minX)), y = min(1 - minSize, max(0, rect.minY))
        let w = min(1 - x, max(minSize, rect.width)), h = min(1 - y, max(minSize, rect.height))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

// MARK: - Project

/// The editable state of one video: timeline edits plus the look. Persisted
/// next to a recording (or in the app's project store for other files) and
/// autosaved, so closing the editor never loses work.
///
/// Segments stay reference types because the timeline edits them in place;
/// undo snapshots and persistence go through `encoded()`, which deep-copies.
final class VideoProject: Codable {
    static let currentVersion = 1

    var version = VideoProject.currentVersion
    /// Source duration when the project was saved; a different source length
    /// means the file changed and the project no longer applies.
    var sourceDuration: Double
    var trimStart: Double
    var trimEnd: Double
    var muted = false
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    var look: VideoLook

    var zooms: [VideoZoomSegment] = []
    var censors: [VideoCensorSegment] = []
    var texts: [VideoTextSegment] = []
    var cuts: [VideoCutSegment] = []
    var speeds: [VideoSpeedSegment] = []
    var freezes: [VideoFreezeSegment] = []
    var captions: [VideoCaptionSegment] = []
    var annotations: [VideoAnnotationSegment] = []
    var overlays: [VideoOverlaySegment] = []
    /// Clips, pictures and title cards shown between moments of the recording.
    var inserts: [VideoInsertSegment] = []
    /// Voice-over, music and other sounds besides the recording's own.
    var audioClips: [VideoAudioClip] = []
    /// Stretches where the webcam isn't its bubble.
    var cameraLayouts: [VideoCameraLayoutSegment] = []
    /// Named moments: chapters and places to come back to.
    var markers: [VideoMarker] = []
    /// How the recording's own sound plays in this edit.
    var audio = VideoAudioSettings()
    /// Fades of the whole edit from and to black, in output seconds.
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    /// Correction of the recording's own picture.
    var color = VideoColorAdjustment()
    /// The look preset this project was given last, by hand or as the
    /// default for new recordings.
    var lookPresetID: UUID?
    /// Zooms were placed automatically when the take first opened. Stays
    /// true when they are undone or deleted, so it happens only once.
    var placedZoomsOnOpen = false

    static let maxFade: Double = 5

    init(sourceDuration: Double, look: VideoLook) {
        self.sourceDuration = sourceDuration
        self.trimStart = 0
        self.trimEnd = sourceDuration
        self.look = look
    }

    private enum CodingKeys: String, CodingKey {
        case version, sourceDuration, trimStart, trimEnd, muted, crop, look
        case zooms, censors, texts, cuts, speeds, freezes, captions, annotations, overlays
        case inserts, audioClips, cameraLayouts, markers, audio, fadeIn, fadeOut
        case color, lookPresetID, placedZoomsOnOpen
    }

    required init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.decode(.version, or: VideoProject.currentVersion)
        let duration = c.decode(.sourceDuration, or: 0.0)
        sourceDuration = duration.isFinite && duration > 0 ? duration : 0
        let start = c.decode(.trimStart, or: 0.0), end = c.decode(.trimEnd, or: sourceDuration)
        trimStart = start.isFinite ? min(max(0, start), sourceDuration) : 0
        trimEnd = end.isFinite ? min(max(trimStart, end), sourceDuration) : sourceDuration
        // The timeline keeps a tenth of a second at the least, and 0.4 + 0.1
        // - 0.4 is a hair less. Every export starts from such a copy.
        if trimEnd - trimStart < 0.0999 { trimStart = 0; trimEnd = sourceDuration }
        muted = c.decode(.muted, or: false)
        crop = VideoProjectLimits.normalizedRect(c.decode(.crop, or: CGRect(x: 0, y: 0, width: 1, height: 1)))
        look = c.decode(.look, or: VideoLook())
        zooms = Self.lenientArray(c, .zooms)
        censors = Self.lenientArray(c, .censors)
        texts = Self.lenientArray(c, .texts)
        cuts = Self.lenientArray(c, .cuts)
        speeds = Self.lenientArray(c, .speeds)
        freezes = Self.lenientArray(c, .freezes)
        captions = Self.lenientArray(c, .captions)
        annotations = Self.lenientArray(c, .annotations)
        overlays = Self.lenientArray(c, .overlays)
        inserts = Self.lenientArray(c, .inserts)
        audioClips = Self.lenientArray(c, .audioClips)
        cameraLayouts = Self.lenientArray(c, .cameraLayouts)
        markers = Self.lenientArray(c, .markers)
        audio = c.decode(.audio, or: VideoAudioSettings())
        fadeIn = VideoProjectLimits.clamp(c.decode(.fadeIn, or: 0), 0...Self.maxFade, 0)
        fadeOut = VideoProjectLimits.clamp(c.decode(.fadeOut, or: 0), 0...Self.maxFade, 0)
        color = c.decode(.color, or: VideoColorAdjustment())
        lookPresetID = c.decodeOptional(.lookPresetID)
        placedZoomsOnOpen = c.decode(.placedZoomsOnOpen, or: false)
        sanitizeSegments()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(sourceDuration, forKey: .sourceDuration)
        try c.encode(trimStart, forKey: .trimStart)
        try c.encode(trimEnd, forKey: .trimEnd)
        try c.encode(muted, forKey: .muted)
        try c.encode(crop, forKey: .crop)
        try c.encode(look, forKey: .look)
        try c.encode(zooms, forKey: .zooms)
        try c.encode(censors, forKey: .censors)
        try c.encode(texts, forKey: .texts)
        try c.encode(cuts, forKey: .cuts)
        try c.encode(speeds, forKey: .speeds)
        try c.encode(freezes, forKey: .freezes)
        try c.encode(captions, forKey: .captions)
        try c.encode(annotations, forKey: .annotations)
        try c.encode(overlays, forKey: .overlays)
        try c.encode(inserts, forKey: .inserts)
        try c.encode(audioClips, forKey: .audioClips)
        try c.encode(cameraLayouts, forKey: .cameraLayouts)
        try c.encode(markers, forKey: .markers)
        try c.encode(audio, forKey: .audio)
        try c.encode(fadeIn, forKey: .fadeIn)
        try c.encode(fadeOut, forKey: .fadeOut)
        try c.encode(color, forKey: .color)
        try c.encodeIfPresent(lookPresetID, forKey: .lookPresetID)
        try c.encode(placedZoomsOnOpen, forKey: .placedZoomsOnOpen)
    }

    /// One corrupt segment costs that segment, not the project.
    private static func lenientArray<T: Decodable>(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [T] {
        guard var list = try? c.nestedUnkeyedContainer(forKey: key) else { return [] }
        var result: [T] = []
        while !list.isAtEnd {
            if let value = try? list.decode(T.self) { result.append(value) }
            else if (try? list.decode(DiscardedValue.self)) == nil { break }
        }
        return result
    }

    private struct DiscardedValue: Decodable { init(from decoder: Decoder) throws {} }

    /// Drops segments that fall outside the source or have invalid ranges.
    func sanitizeSegments() {
        let d = sourceDuration
        func valid(_ s: Double, _ e: Double) -> Bool { s.isFinite && e.isFinite && s >= 0 && e > s && s < d }
        zooms = zooms.filter { valid($0.startTime, $0.endTime) }
        for z in zooms { z.endTime = min(z.endTime, d) }
        censors = censors.filter { valid($0.startTime, $0.endTime) }
        for s in censors { s.endTime = min(s.endTime, d) }
        texts = texts.filter { valid($0.startTime, $0.endTime) }
        for s in texts { s.endTime = min(s.endTime, d) }
        cuts = cuts.filter { valid($0.startTime, $0.endTime) }
        for s in cuts { s.endTime = min(s.endTime, d) }
        speeds = speeds.filter { valid($0.startTime, $0.endTime) }
        for s in speeds { s.endTime = min(s.endTime, d) }
        freezes = freezes.filter { $0.atTime.isFinite && $0.atTime >= 0 && $0.atTime < d }
        // One that is over before the freeze it appears in starts and ends at the same time.
        captions = captions.filter { valid($0.startTime, $0.endTime) || $0.start < $0.end && valid($0.startTime, d) }
        annotations = annotations.filter { valid($0.startTime, $0.endTime) && !$0.annotationData.isEmpty }
        for s in annotations { s.endTime = min(s.endTime, d) }
        overlays = overlays.filter { $0.startTime.isFinite && $0.startTime >= 0 && $0.startTime < d && !$0.fileName.isEmpty }
        // An outro sits at the very end of the recording.
        inserts = inserts.filter { $0.atTime.isFinite && $0.atTime >= 0 && $0.atTime <= d && $0.isComplete }
        audioClips = audioClips.filter { $0.startTime.isFinite && $0.startTime >= 0 && $0.startTime < d && !$0.fileName.isEmpty }
        cameraLayouts = cameraLayouts.filter { valid($0.startTime, $0.endTime) }
        for s in cameraLayouts { s.endTime = min(s.endTime, d) }
        markers = markers.filter { $0.time.isFinite && $0.time >= 0 && $0.time <= d }.sorted { $0.time < $1.time }
    }

    // MARK: Snapshots

    func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }

    static func decode(_ data: Data) -> VideoProject? {
        guard let project = try? JSONDecoder().decode(VideoProject.self, from: data),
              project.sourceDuration > 0 else { return nil }
        return project
    }

    /// Deep copy (segments included).
    func copy() -> VideoProject? { VideoProject.decode(encoded()) }

    /// Whether the project changes the output relative to the source file.
    var hasEdits: Bool {
        trimStart > 0.01 || sourceDuration - trimEnd > 0.01 || muted
            || crop != CGRect(x: 0, y: 0, width: 1, height: 1)
            || look.frame.drawsBackground
            || !zooms.isEmpty || !censors.isEmpty || !texts.isEmpty || !cuts.isEmpty
            || !speeds.isEmpty || !freezes.isEmpty || !captions.isEmpty || !annotations.isEmpty || !overlays.isEmpty
            || !inserts.isEmpty || !audioClips.isEmpty || !cameraLayouts.isEmpty
            || audio.changesSound || fadeIn > 0 || fadeOut > 0
            || !color.isNeutral
    }
}

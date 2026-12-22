import CoreGraphics
import Foundation

/// A background gradient made by the user: 2 to 4 colors, linear or radial.
/// `VideoBackgroundStyle.gradientID` "custom" selects it; builds that don't
/// know it resolve that id to a built-in gradient.
nonisolated struct VideoCustomGradient: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case linear, radial }

    struct Stop: Codable, Equatable, Sendable {
        /// Drawn opaque: a background has nothing behind it.
        var color: VideoRGBA
        /// 0 at the start (linear) or the center (radial), 1 at the end.
        var location: Double

        init(_ color: VideoRGBA, at location: Double) {
            self.color = VideoRGBA(color.r, color.g, color.b)
            self.location = VideoProjectLimits.unit(location)
        }

        private enum CodingKeys: String, CodingKey { case color, location }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // A stop without a color is no stop; the others still count.
            let color = try c.decode(VideoRGBA.self, forKey: .color)
            self.init(color, at: c.decode(.location, or: 0))
        }
    }

    /// `VideoBackgroundStyle.gradientID` of a custom gradient.
    static let id = "custom"
    static let stopCount: ClosedRange<Int> = 2...4
    static let standardStops = [Stop(VideoRGBA(0.29, 0.26, 0.93), at: 0), Stop(VideoRGBA(0.93, 0.36, 0.62), at: 1)]

    var kind: Kind = .linear
    /// Direction of a linear gradient in degrees, clockwise from straight up:
    /// 0 ends at the top edge, 90 at the right one.
    var angle: Double = 135
    /// Two to four stops, by location.
    private(set) var stops: [Stop]

    init(kind: Kind = .linear, angle: Double = 135, stops: [Stop] = Self.standardStops) {
        self.kind = kind
        self.angle = Self.normalizedAngle(angle)
        self.stops = Self.valid(stops)
    }

    private enum CodingKeys: String, CodingKey { case kind, angle, stops }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var stops: [Stop] = []
        if var list = try? c.nestedUnkeyedContainer(forKey: .stops) {
            while !list.isAtEnd {
                if let stop = try? list.decode(Stop.self) { stops.append(stop) }
                else if (try? list.decode(Unreadable.self)) == nil { break }
            }
        }
        self.init(kind: c.decode(.kind, or: .linear), angle: c.decode(.angle, or: 135), stops: stops)
    }

    private struct Unreadable: Decodable { init(from decoder: Decoder) throws {} }

    private static func valid(_ stops: [Stop]) -> [Stop] {
        let kept = Array(stops.prefix(stopCount.upperBound))
        guard kept.count >= stopCount.lowerBound else { return standardStops }
        return sorted(kept)
    }

    /// By location; stops at the same place keep their order.
    private static func sorted(_ stops: [Stop]) -> [Stop] {
        stops.enumerated().sorted {
            $0.element.location == $1.element.location ? $0.offset < $1.offset : $0.element.location < $1.element.location
        }.map(\.element)
    }

    private static func normalizedAngle(_ angle: Double) -> Double {
        guard angle.isFinite else { return 135 }
        // 360 stays: the end of the slider, the same direction as 0.
        if (0...360).contains(angle) { return angle }
        let turned = angle.truncatingRemainder(dividingBy: 360)
        return turned < 0 ? turned + 360 : turned
    }

    // MARK: Editing

    var canAddStop: Bool { stops.count < Self.stopCount.upperBound }
    var canRemoveStop: Bool { stops.count > Self.stopCount.lowerBound }

    /// The color at `location`, mixed from the stops around it.
    func color(at location: Double) -> VideoRGBA {
        guard let first = stops.first, let last = stops.last else { return .black }
        if location <= first.location { return first.color }
        if location >= last.location { return last.color }
        for (a, b) in zip(stops, stops.dropFirst()) where location <= b.location {
            let span = b.location - a.location
            let f = span > 0 ? (location - a.location) / span : 1
            return VideoRGBA(a.color.r + (b.color.r - a.color.r) * f, a.color.g + (b.color.g - a.color.g) * f,
                             a.color.b + (b.color.b - a.color.b) * f)
        }
        return last.color
    }

    /// Adds a stop with the color already shown there, so nothing jumps.
    /// - Returns: Its index, or nil when there is no room for another.
    @discardableResult
    mutating func addStop(at location: Double) -> Int? {
        guard canAddStop else { return nil }
        let stop = Stop(color(at: location), at: location)
        let index = stops.firstIndex { $0.location > stop.location } ?? stops.count
        stops.insert(stop, at: index)
        return index
    }

    /// A place for a new stop when none was pointed at: the widest gap.
    var roomiestLocation: Double {
        var best = (from: 0.0, to: stops.first?.location ?? 1)
        for (a, b) in zip(stops, stops.dropFirst()) where b.location - a.location > best.to - best.from {
            best = (a.location, b.location)
        }
        if let last = stops.last, 1 - last.location > best.to - best.from { best = (last.location, 1) }
        return (best.from + best.to) / 2
    }

    mutating func removeStop(at index: Int) {
        guard canRemoveStop, stops.indices.contains(index) else { return }
        stops.remove(at: index)
    }

    /// Moves a stop, never past its neighbours: a stop that swapped places
    /// would change which color is being dragged.
    mutating func moveStop(at index: Int, to location: Double) {
        guard stops.indices.contains(index) else { return }
        let low = index > 0 ? stops[index - 1].location : 0
        let high = index < stops.count - 1 ? stops[index + 1].location : 1
        stops[index].location = VideoProjectLimits.clamp(location, low...high, stops[index].location)
    }

    mutating func setColor(_ color: VideoRGBA, at index: Int) {
        guard stops.indices.contains(index) else { return }
        stops[index].color = VideoRGBA(color.r, color.g, color.b)
    }

    mutating func reverse() {
        stops = stops.reversed().map { Stop($0.color, at: 1 - $0.location) }
    }

    // MARK: Drawing

    /// Draws the gradient over `rect`. The canvas and every swatch use this,
    /// so a swatch shows what the video gets.
    /// - Parameter flipped: The context's y axis points down.
    func draw(in rect: CGRect, context: CGContext, flipped: Bool = false) {
        guard rect.width > 0, rect.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let gradient = CGGradient(colorsSpace: space,
                                        colors: stops.map { CGColor(srgbRed: $0.color.r, green: $0.color.g, blue: $0.color.b, alpha: 1) } as CFArray,
                                        locations: stops.map { CGFloat($0.location) }) else { return }
        context.saveGState()
        context.clip(to: rect)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        switch kind {
        case .linear:
            let (dx, dy) = direction
            // Just long enough that the first and last color reach the
            // corners the line points at.
            let half = (abs(rect.width * dx) + abs(rect.height * dy)) / 2
            let up = flipped ? -dy : dy
            context.drawLinearGradient(gradient, start: CGPoint(x: center.x - dx * half, y: center.y - up * half),
                                       end: CGPoint(x: center.x + dx * half, y: center.y + up * half), options: options)
        case .radial:
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                       endRadius: hypot(rect.width, rect.height) / 2, options: options)
        }
        context.restoreGState()
    }

    /// Unit vector the colors run along, y up.
    private var direction: (dx: CGFloat, dy: CGFloat) {
        let radians = CGFloat(angle) * .pi / 180
        return (sin(radians), cos(radians))
    }
}

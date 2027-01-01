import Foundation

/// What of a timeline item's text fits into the item. Pure, like the flags
/// below, so that the rules can be tested without drawing.
nonisolated struct VideoTimelineLabel: Equatable {
    var showsSymbol = false
    /// Points the title gets; nil when they would be too few to be of use.
    var title: CGFloat?
    var showsSubtitle = false

    /// Between the item's edges and its words.
    static let leading: CGFloat = 7, trailing: CGFloat = 6
    static let symbolGap: CGFloat = 4
    /// A title cut off earlier than this says nothing: "1…" could be any zoom.
    static let shortestTitle: CGFloat = 34

    /// - Parameters:
    ///   - width: Of the item.
    ///   - symbol: Width of its symbol; nil for an item without one.
    ///   - title: What the title needs.
    ///   - subtitle: What the small words behind it need, their distance included.
    ///   - margin: What a symbol that stands alone keeps free on both sides.
    static func fit(in width: CGFloat, symbol: CGFloat?, title: CGFloat, subtitle: CGFloat? = nil, margin: CGFloat = 3) -> VideoTimelineLabel {
        let room = width - leading - trailing
        let useful = min(title, shortestTitle)
        if title > 0, let symbol, room - symbol - symbolGap >= useful {
            return VideoTimelineLabel(showsSymbol: true, title: min(title, room - symbol - symbolGap),
                                      showsSubtitle: subtitle.map { symbol + symbolGap + title + $0 <= room } ?? false)
        }
        // The words say more than the symbol.
        if title > 0, room >= useful {
            return VideoTimelineLabel(title: min(title, room), showsSubtitle: symbol == nil && (subtitle.map { title + $0 <= room } ?? false))
        }
        return VideoTimelineLabel(showsSymbol: symbol.map { width >= $0 + 2 * margin } ?? false)
    }
}

/// Where the flags of the markers stand on the ruler: each at its moment, and
/// none over the next one's.
nonisolated enum VideoMarkerFlags {
    struct Flag: Equatable {
        var x: CGFloat
        var width: CGFloat
        var showsName: Bool
    }

    static let longest: CGFloat = 120
    /// Without its name, and where markers stand close together.
    static let bare: CGFloat = 9, narrowest: CGFloat = 4
    static let gap: CGFloat = 2
    /// How far a flag begins before its moment: the pole is centered on it.
    static let pole: CGFloat = 1

    /// - Parameters:
    ///   - markers: By time: where each is, and what its name needs with room around it; 0 for none.
    ///   - end: Where the timeline ends.
    static func layout(_ markers: [(x: CGFloat, name: CGFloat)], end: CGFloat) -> [Flag] {
        var flags: [Flag] = []
        for (index, marker) in markers.enumerated() {
            let left = marker.x - pole, name = min(marker.name, longest)
            let isLast = index == markers.count - 1
            let room = (isLast ? end : markers[index + 1].x - pole - gap) - left
            // A name that reaches past the end of the timeline goes to the
            // other side of its pole, if nothing stands there.
            if isLast, name > room, marker.x + pole - name >= (flags.last.map { $0.x + $0.width + gap } ?? 0) {
                flags.append(Flag(x: marker.x + pole - name, width: name, showsName: true))
            } else if name > 0, room >= min(name, VideoTimelineLabel.shortestTitle) {
                flags.append(Flag(x: left, width: min(name, room), showsName: true))
            } else {
                flags.append(Flag(x: left, width: max(narrowest, min(bare, room)), showsName: false))
            }
        }
        return flags
    }
}

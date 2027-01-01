import CoreGraphics
import Foundation

/// How far Auto Scroll moves the page next, decided from what its last steps did.
///
/// A step may only be as long as `ScrollFrameMatcher` can still place exactly,
/// and apps turn the same wheel event into different distances. So each step is
/// measured, and the next one is sized from that. Pure: `ScrollCaptureController`
/// posts the events and measures.
nonisolated struct AutoScrollPlan {

    enum Unit: Equatable {
        /// Points, as a trackpad sends them.
        case points
        /// Lines, as a mouse wheel sends them. Some apps react to these only.
        case lines
    }

    enum Next: Equatable {
        /// Scroll by this much; negative goes back.
        case scroll(amount: Int, unit: Unit)
        /// Look again without scrolling: what the last frame showed may have been passing.
        case lookAgain
        case stop(Stop)
    }

    enum Stop: Equatable {
        case endOfPage
        /// Nothing moved, whatever was sent.
        case cannotScroll
        /// The page shows nothing of what was captured last, even after going back.
        case lostPage
    }

    /// Parts of the scrolling area one step moves, for the speeds in Settings
    /// (1...4). `ScrollStepSizeTests` checks each on busy pages.
    static func share(speed: Int) -> Double {
        switch speed {
        case 1: return 0.12
        case 2: return 0.2
        case 4: return 0.4
        default: return 0.3
        }
    }

    /// The first step's part: how much of the frame scrolls, and how far an
    /// app moves for a point, is only known after it.
    private static let firstShare = 0.12

    /// Steps without movement that mean the end of a page that scrolled before.
    static let stillStepsAtTheEnd = 3
    /// Steps without movement before another unit is tried, or none is left.
    static let stillStepsPerUnit = 2
    /// How much longer a step may be than the last one that moved the page. Two
    /// short moves in a row can also mean that a page ran into its end; if it then
    /// loads more, a step sized from them would go far past what can be placed.
    static let growth = 1.5
    /// Times the page may be lost without any progress in between.
    static let maximumSetbacks = 4

    private let target: Double
    /// The share the next step uses: the target, unless the page was just lost.
    private var share: Double
    /// Pixels of the scrolling area.
    private var area: Int
    private var unit = Unit.points
    /// Pixels the page moves for one point or line.
    private var pixelsPerUnit: Double
    /// A distance per point or line that was shorter than that, seen once.
    private var shorter: Double?
    private let scale: Double
    /// What was sent for the last step that moved the page.
    private var lastWorking: Int?

    private var hasMoved: Bool
    private var stillSteps = 0
    private var setbacks = 0
    /// What was sent since the page was last placed, to take it back exactly.
    private var outstanding = 0
    private enum Doubt { case none, looking, wentBack, lookingAgain }
    private var doubt = Doubt.none

    /// - Parameters:
    ///   - area: pixels of the frame that scroll, along the scroll direction.
    ///   - scale: pixels per point.
    ///   - hasMoved: whether the page scrolled earlier in this capture. If so,
    ///     standing still means its end; otherwise it can't be scrolled.
    init(speed: Int, area: Int, scale: CGFloat, hasMoved: Bool) {
        target = Self.share(speed: speed)
        share = min(target, Self.firstShare)
        self.area = max(1, area)
        self.scale = max(1, Double(scale))
        pixelsPerUnit = self.scale
        self.hasMoved = hasMoved
    }

    /// Headers and pinned bars turn up as the page scrolls. What is left is what a step may use.
    mutating func limitArea(to pixels: Int) { area = max(1, min(area, pixels)) }

    mutating func next() -> Next {
        switch doubt {
        case .looking, .lookingAgain:
            return .lookAgain
        case .wentBack:
            let back = outstanding
            outstanding = 0
            return back == 0 ? .lookAgain : .scroll(amount: -back, unit: unit)
        case .none:
            break
        }
        if setbacks >= Self.maximumSetbacks { return .stop(.lostPage) }
        if stillSteps >= Self.stillStepsAtTheEnd, hasMoved { return .stop(.endOfPage) }
        if !hasMoved, stillSteps >= Self.stillStepsPerUnit {
            guard unit == .points else { return .stop(.cannotScroll) }
            unit = .lines
            stillSteps = 0
            // Unknown until the first line has been measured: 10 points is what AppKit uses.
            pixelsPerUnit = 10 * scale
            shorter = nil
            lastWorking = nil
        }
        let wanted = Double(area) * share / max(0.1, pixelsPerUnit)
        var most = unit == .points ? 4000 : 40
        if let lastWorking { most = min(most, max(lastWorking + 1, Int(Double(lastWorking) * Self.growth))) }
        let amount = max(1, min(most, Int(wanted)))
        outstanding += amount
        return .scroll(amount: amount, unit: unit)
    }

    /// What the last action did.
    /// - Parameter moved: pixels the page moved forward since the frame placed
    ///   before it, or nil when the page couldn't be placed.
    mutating func record(moved: Int?) {
        guard let moved else { return recordLoss() }
        let wasLost = doubt != .none
        doubt = .none
        let sent = outstanding
        outstanding = 0
        if moved > 0 {
            hasMoved = true
            stillSteps = 0
            if sent > 0 {
                learn(Double(moved) / Double(sent))
                lastWorking = sent
            }
            // A page that was lost on the way is only fine again once it got further.
            if !wasLost { setbacks = 0 }
            share = min(target, share * Self.growth)
        } else if !wasLost {
            stillSteps += 1
        }
    }

    /// Several things can hide where a page is for a moment. So: look again,
    /// then take the step back and look twice, then try a shorter one.
    private mutating func recordLoss() {
        stillSteps = 0
        switch doubt {
        case .none:
            doubt = .looking
        case .looking:
            doubt = .wentBack
            setbacks += 1
            share = max(0.06, share / 2)
        case .wentBack:
            doubt = .lookingAgain
        case .lookingAgain:
            // Not even back where it was: there is nothing left to try.
            doubt = .none
            setbacks = Self.maximumSetbacks
        }
    }

    /// Believes a longer distance at once and a shorter one when it comes twice:
    /// the last step of a page, and one still under way, only look short.
    private mutating func learn(_ measured: Double) {
        if measured >= pixelsPerUnit {
            pixelsPerUnit = measured
            shorter = nil
        } else if let before = shorter {
            pixelsPerUnit = max(before, measured)
            shorter = nil
        } else {
            shorter = measured
        }
    }
}

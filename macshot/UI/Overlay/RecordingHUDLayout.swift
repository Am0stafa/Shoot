import CoreGraphics
import Foundation

/// Where everything in the recording bar sits. The width is settled before
/// the take starts and never follows the timer: a bar that resized under the
/// pointer would move the button being clicked.
nonisolated struct RecordingHUDLayout: Equatable, Sendable {
    static let height: CGFloat = 32
    static let buttonSide: CGFloat = 24
    /// The right end, past the separator, moves the bar.
    static let dragZoneWidth: CGFloat = 28

    let width: CGFloat
    let stop: CGRect
    let pause: CGRect
    /// Away from Restart and Discard: it is pressed without looking.
    let flag: CGRect
    let notes: CGRect
    let dot: CGRect
    /// Room for the time, up to 999 minutes.
    let time: CGRect
    /// The microphone and its level. Nil for a take that doesn't record one.
    let microphone: CGRect?
    /// How many never-recorded apps run. Nil when the user has none.
    let hiddenApps: CGRect?
    let restart: CGRect
    let discard: CGRect
    let separatorX: CGFloat
    let handle: CGRect

    init(showsMicrophone: Bool = false, showsHiddenApps: Bool = false) {
        let height = Self.height, side = Self.buttonSide
        func button(at x: CGFloat) -> CGRect {
            CGRect(x: x, y: (height - side) / 2, width: side, height: side)
        }
        stop = button(at: 6)
        pause = button(at: stop.maxX + 2)
        flag = button(at: pause.maxX + 2)
        notes = button(at: flag.maxX + 2)
        dot = CGRect(x: notes.maxX + 7, y: (height - 8) / 2, width: 8, height: 8)
        time = CGRect(x: dot.maxX + 4, y: 0, width: 54, height: height)
        microphone = showsMicrophone ? CGRect(x: time.maxX + 2, y: 4, width: 22, height: height - 8) : nil
        hiddenApps = showsHiddenApps ? CGRect(x: (microphone ?? time).maxX + 4, y: 4, width: 34, height: height - 8) : nil
        restart = button(at: (hiddenApps ?? microphone ?? time).maxX + 4)
        discard = button(at: restart.maxX + 2)
        separatorX = discard.maxX + 4
        width = separatorX + 2 + Self.dragZoneWidth
        handle = CGRect(x: width - 26, y: (height - 16) / 2, width: 20, height: 16)
    }

    /// Room for the words that stand in for the time: "Starting…" before the
    /// first frame, "Discard?" and "Restart?" while the button at `end` waits
    /// for its second click. Whatever sits between the time and that button
    /// gives way to them; the button itself stays where the pointer is.
    func message(upTo end: CGRect) -> CGRect {
        CGRect(x: time.minX, y: 0, width: end.minX - 4 - time.minX, height: Self.height)
    }

    var dragZone: CGRect {
        CGRect(x: width - Self.dragZoneWidth, y: 0, width: Self.dragZoneWidth, height: Self.height)
    }
}

/// Elapsed recording time as the bar and the menu bar show it.
nonisolated enum RecordingTimeText {
    static func string(seconds: Int) -> String {
        let seconds = max(0, seconds)
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

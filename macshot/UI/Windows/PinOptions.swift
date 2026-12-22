import Foundation

/// What the user chose for one pin in its menu.
nonisolated struct PinOptions: Equatable {
    static let opacities: [Double] = [1, 0.8, 0.6, 0.4]

    var opacity = 1.0
    /// Clicks and scrolling go to what is under the pin.
    var isLocked = false
    /// macshot's own screenshots and recordings never have it, and macOS is
    /// asked to keep it out of what other apps capture.
    var isHiddenFromCaptures = false
}

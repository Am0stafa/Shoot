import Foundation

/// The scroll capture settings, read once when a capture starts.
nonisolated struct ScrollCaptureSettings {
    var startsAutoScroll = false
    /// 1 (slow) to 4.
    var speed = 3
    /// Pixels along the scroll direction; 0 is unlimited.
    var maximumLength = 30_000
    var findsPinnedContent = true

    static func stored(in defaults: UserDefaults = .standard) -> ScrollCaptureSettings {
        var settings = ScrollCaptureSettings()
        settings.startsAutoScroll = defaults.object(forKey: "scrollAutoScrollEnabled") as? Bool ?? settings.startsAutoScroll
        settings.speed = defaults.object(forKey: "scrollAutoScrollSpeed") as? Int ?? settings.speed
        settings.maximumLength = max(0, defaults.object(forKey: "scrollMaxHeight") as? Int ?? settings.maximumLength)
        settings.findsPinnedContent = defaults.object(forKey: "scrollFrozenDetection") as? Bool ?? settings.findsPinnedContent
        return settings
    }
}

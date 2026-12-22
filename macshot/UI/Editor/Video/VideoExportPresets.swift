import Foundation

/// A named set of export settings, for one click in the export panel: a
/// common destination, or one the user saved.
///
/// Saved presets are JSON in the preferences. They decode leniently: a field
/// this build doesn't know or can't read costs that field, never the list.
struct VideoExportPreset: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    /// Only what `settings.format` uses counts (`applied(to:)`).
    var settings: VideoExportSettings
    /// Whether the picture is meant to be taller than it is wide.
    var isVertical = false

    /// Longest name, so the menu stays readable.
    static let nameLimit = 60

    init(id: String = UUID().uuidString, name: String, isVertical: Bool = false, settings: VideoExportSettings) {
        self.id = id
        self.name = name
        self.isVertical = isVertical
        self.settings = settings
    }

    /// `current` with what this preset says. It says nothing about settings
    /// its format has no use for: those stay as the user left them for the
    /// other formats.
    func applied(to current: VideoExportSettings) -> VideoExportSettings {
        var result = current
        let format = settings.format
        result.format = format
        if format == .gif {
            result.gifFPS = settings.gifFPS
            result.gifLoop = settings.gifLoop
        } else if format.hasPicture {
            result.frameRate = settings.frameRate
        }
        if format.hasPicture { result.resolution = settings.resolution }
        if format.compression != nil {
            result.sizeLimit = settings.sizeLimit
            // A size limit decides the quality.
            if settings.sizeLimit == nil { result.quality = settings.quality }
        }
        if format.keepsTransparency { result.transparentBackground = settings.transparentBackground }
        return result
    }

    /// Whether an export with `current` is an export with this preset.
    func matches(_ current: VideoExportSettings) -> Bool { applied(to: current) == current }

    // MARK: Storage

    private enum CodingKeys: String, CodingKey {
        case id, name, format, resolution, quality, frameRate, sizeLimit, transparentBackground, gifFPS, gifLoop
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Without these two it would export something else than it says.
        name = try values.decode(String.self, forKey: .name)
        guard let format = VideoExportFormat(rawValue: try values.decode(String.self, forKey: .format)) else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "unknown format")
        }
        id = values.decodeOptional(.id) ?? name
        var settings = VideoExportSettings()
        settings.format = format
        if let raw: String = values.decodeOptional(.resolution), let resolution = VideoExportResolution(storedValue: raw) {
            settings.resolution = resolution
        }
        if let raw: String = values.decodeOptional(.quality), let quality = VideoQuality(rawValue: raw) { settings.quality = quality }
        if let raw: String = values.decodeOptional(.frameRate), let rate = VideoExportFrameRate(storedValue: raw) { settings.frameRate = rate }
        if let limit: Int = values.decodeOptional(.sizeLimit), VideoExportSettings.sizeLimits.contains(limit) { settings.sizeLimit = limit }
        settings.transparentBackground = values.decode(.transparentBackground, or: false)
        settings.gifFPS = VideoExportSettings.gifRate(values.decode(.gifFPS, or: 0))
        if let raw: String = values.decodeOptional(.gifLoop), let loop = GIFLoop(rawValue: raw) { settings.gifLoop = loop }
        self.settings = settings
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(settings.format.rawValue, forKey: .format)
        try values.encode(settings.resolution.storedValue, forKey: .resolution)
        try values.encode(settings.quality.rawValue, forKey: .quality)
        try values.encode(settings.frameRate.storedValue, forKey: .frameRate)
        try values.encodeIfPresent(settings.sizeLimit, forKey: .sizeLimit)
        try values.encode(settings.transparentBackground, forKey: .transparentBackground)
        try values.encode(settings.gifFPS, forKey: .gifFPS)
        try values.encode(settings.gifLoop.rawValue, forKey: .gifLoop)
    }
}

/// The presets of the export menu: common destinations, then the user's.
enum VideoExportPresetStore {
    static let customPresetsKey = "videoExportCustomPresets"

    static var builtIns: [VideoExportPreset] {
        func preset(_ id: String, _ name: String, _ format: VideoExportFormat = .mp4, isVertical: Bool = false,
                    _ change: (inout VideoExportSettings) -> Void) -> VideoExportPreset {
            var settings = VideoExportSettings()
            settings.format = format
            change(&settings)
            return VideoExportPreset(id: id, name: name, isVertical: isVertical, settings: settings)
        }
        return [
            preset("youtube-1080p", L("YouTube 1080p")) { $0.resolution = .longEdge(1920) },
            preset("youtube-4k", L("YouTube 4K")) { $0.resolution = .longEdge(3840) },
            preset("social-vertical", L("Social vertical"), isVertical: true) {
                $0.resolution = .longEdge(1920)
                $0.frameRate = .fixed(30)
            },
            preset("slack-email", L("Slack or email (under 25 MB)")) { $0.sizeLimit = 25 },
            preset("github", L("GitHub (under 10 MB)")) { $0.sizeLimit = 10 },
            preset("docs-gif", L("Docs GIF"), .gif) { _ in },
            preset("final-cut", L("Final Cut (ProRes)"), .prores422) { _ in },
        ]
    }

    /// The user's presets, oldest first. One for a format this Mac can't
    /// encode is among them: it came from another Mac and may go back there.
    static func custom(defaults: UserDefaults = .standard) -> [VideoExportPreset] {
        guard let data = defaults.data(forKey: customPresetsKey),
              let saved = LenientArrayDecoder.decode(VideoExportPreset.self, from: data) else { return [] }
        var names = Set<String>(), ids = Set<String>()
        return saved.filter { !$0.name.isEmpty && names.insert($0.name).inserted && ids.insert($0.id).inserted }
    }

    /// The preset `settings` are, preferring the one picked last: two can say
    /// the same. Nil when the settings are nobody's.
    static func preset(for settings: VideoExportSettings, picked id: String?, defaults: UserDefaults = .standard) -> VideoExportPreset? {
        let matching = (custom(defaults: defaults) + builtIns).filter { $0.matches(settings) }
        // A wide video at 30 fps isn't meant for a phone unless the user says so.
        return matching.first { $0.id == id } ?? matching.first { !$0.isVertical }
    }

    // MARK: Changing the user's

    enum NameProblem: Equatable { case empty, builtIn, taken }

    static func cleaned(_ name: String) -> String {
        let line = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(line.prefix(VideoExportPreset.nameLimit))
    }

    /// Why `name` can't be used as it is; nil when it can.
    /// - Parameter id: The preset being renamed; nil for a new one.
    static func problem(withName name: String, for id: String? = nil, defaults: UserDefaults = .standard) -> NameProblem? {
        let name = cleaned(name)
        func isSame(_ preset: VideoExportPreset) -> Bool { preset.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        if name.isEmpty { return .empty }
        if builtIns.contains(where: isSame) { return .builtIn }
        return custom(defaults: defaults).contains { $0.id != id && isSame($0) } ? .taken : nil
    }

    /// Saves `settings` under `name`, in the place of a preset that already
    /// has it. Nil when the name can't be used.
    @discardableResult
    static func save(_ settings: VideoExportSettings, named name: String, defaults: UserDefaults = .standard) -> VideoExportPreset? {
        let problem = problem(withName: name, defaults: defaults)
        guard problem == nil || problem == .taken else { return nil }
        var presets = custom(defaults: defaults)
        let name = cleaned(name)
        let index = presets.firstIndex { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        let preset = VideoExportPreset(id: index.map { presets[$0].id } ?? UUID().uuidString, name: name, settings: settings)
        if let index { presets[index] = preset } else { presets.append(preset) }
        store(presets, defaults: defaults)
        return preset
    }

    @discardableResult
    static func rename(id: String, to name: String, defaults: UserDefaults = .standard) -> Bool {
        var presets = custom(defaults: defaults)
        guard let index = presets.firstIndex(where: { $0.id == id }),
              problem(withName: name, for: id, defaults: defaults) == nil else { return false }
        presets[index].name = cleaned(name)
        store(presets, defaults: defaults)
        return true
    }

    static func delete(id: String, defaults: UserDefaults = .standard) {
        store(custom(defaults: defaults).filter { $0.id != id }, defaults: defaults)
    }

    private static func store(_ presets: [VideoExportPreset], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        defaults.set(data, forKey: customPresetsKey)
    }
}

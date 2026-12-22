import CryptoKit
import Foundation

/// A named video look (frame, pointer, zoom, keystrokes, camera, captions)
/// that can be saved once and applied to any recording, like Screen Studio
/// presets. Decodes leniently so a preset written by an older build still loads.
nonisolated struct VideoLookPreset: Codable, Equatable, Identifiable, Sendable {
    /// Stays when the preset is renamed or updated.
    let id: UUID
    var name: String
    var look: VideoLook

    init(id: UUID = UUID(), name: String, look: VideoLook) {
        self.id = id
        self.name = name
        self.look = look
    }

    private enum CodingKeys: String, CodingKey { case id, name, look }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.decode(.name, or: "")
        look = c.decode(.look, or: VideoLook())
        id = c.decodeOptional(.id) ?? Self.id(forName: name)
    }

    /// A list written without ids still needs the same ones every time it is
    /// read, or nothing could refer to its presets.
    private static func id(forName name: String) -> UUID {
        let d = Array(SHA256.hash(data: Data(name.utf8)))
        return UUID(uuid: (d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7], d[8], d[9], d[10], d[11], d[12], d[13], d[14], d[15]))
    }
}

extension Notification.Name {
    /// A look was saved, renamed, updated or deleted, or another one became the
    /// look of new recordings.
    static let videoLooksDidChange = Notification.Name("videoLooksDidChange")
}

extension VideoLook {
    /// Names the picture behind the recording, in the folder this look is
    /// about to be used from. Without a picture the last gradient shows.
    /// Other backgrounds drop the name of a picture they don't show.
    nonisolated mutating func setBackgroundPicture(_ name: String?) {
        switch frame.background.kind {
        case .image:
            frame.background.imageName = name
            if name == nil { frame.background.kind = .gradient }
        case .wallpaper: break
        case .gradient, .color: frame.background.imageName = nil
        }
    }
}

nonisolated enum VideoLookError: Error {
    case noName, nameTaken, gone, notALook

    @MainActor var message: String {
        switch self {
        case .noName: return L("Enter a name.")
        case .nameTaken: return L("Another look has this name.")
        case .gone: return L("This look was deleted.")
        case .notALook: return L("This file isn't a saved look, or it is damaged.")
        }
    }
}

/// The saved looks: a list in UserDefaults, in the order they were made, and a
/// folder with a copy of every background picture they use, so a preset
/// outlives the recording it came from. Each picture belongs to one preset and
/// goes with it.
struct VideoLookPresets {
    static let defaultsKey = "videoLookPresets"
    /// The preset new recordings start with; none (or a deleted one) means the
    /// look used last.
    static let startingKey = "videoDefaultLookPreset"
    static let maxNameLength = 60

    /// The user's own; tests put a temporary one here.
    static var standard = VideoLookPresets()

    var defaults = UserDefaults.standard
    var folder = RecordingSessionStore.rootURL.deletingLastPathComponent()
        .appendingPathComponent("VideoLooks", isDirectory: true)

    func all() -> [VideoLookPreset] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let presets = LenientArrayDecoder.decode(VideoLookPreset.self, from: data) else { return [] }
        return presets.filter { !$0.name.isEmpty }
    }

    func preset(_ id: UUID?) -> VideoLookPreset? { id.flatMap { id in all().first { $0.id == id } } }

    /// Names differ by more than their capitals.
    func preset(named name: String) -> VideoLookPreset? {
        all().first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Trims whitespace and caps the length. Returns nil for an empty name.
    static func cleanName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxNameLength))
    }

    // MARK: Changes

    /// Saves `look` under `name`, replacing a preset with the same name in
    /// place so its position in the list is kept.
    /// - Parameter picture: Where the look's background picture is now.
    @discardableResult
    func save(name raw: String, look: VideoLook, picture: URL? = nil) throws -> VideoLookPreset {
        guard let name = Self.cleanName(raw) else { throw VideoLookError.noName }
        let old = preset(named: name)
        return try put(VideoLookPreset(id: old?.id ?? UUID(), name: name, look: look), replacing: old, picture: picture)
    }

    @discardableResult
    func update(_ id: UUID, look: VideoLook, picture: URL? = nil) throws -> VideoLookPreset {
        guard let old = preset(id) else { throw VideoLookError.gone }
        return try put(VideoLookPreset(id: id, name: old.name, look: look), replacing: old, picture: picture)
    }

    func rename(_ id: UUID, to raw: String) throws {
        guard let name = Self.cleanName(raw) else { throw VideoLookError.noName }
        if let other = preset(named: name), other.id != id { throw VideoLookError.nameTaken }
        var presets = all()
        guard let index = presets.firstIndex(where: { $0.id == id }) else { throw VideoLookError.gone }
        presets[index].name = name
        try store(presets)
    }

    func delete(_ id: UUID) throws {
        let presets = all()
        guard let old = presets.first(where: { $0.id == id }) else { return }
        let started = starting?.id == id
        try store(presets.filter { $0.id != id })
        if started { starting = nil }
        removePicture(of: old)
    }

    /// Adds a look from a file, under a name of its own.
    @discardableResult
    func add(_ file: VideoLookFile, fallbackName: String) throws -> VideoLookPreset {
        let name = uniqueName(Self.cleanName(file.name) ?? Self.cleanName(fallbackName) ?? L("Look"))
        var look = file.look
        look.setBackgroundPicture(try file.picture.map { picture in
            let url = newPicture(extension: picture.type)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try picture.data.write(to: url, options: .atomic)
            return url.lastPathComponent
        })
        let preset = VideoLookPreset(name: name, look: look)
        do { try store(all() + [preset]) } catch {
            removePicture(of: preset)
            throw error
        }
        return preset
    }

    private func uniqueName(_ name: String) -> String {
        guard preset(named: name) != nil else { return name }
        for number in 2... {
            let suffix = " \(number)"
            let next = String(name.prefix(Self.maxNameLength - suffix.count)) + suffix
            if preset(named: next) == nil { return next }
        }
        return name
    }

    private func put(_ new: VideoLookPreset, replacing old: VideoLookPreset?, picture: URL?) throws -> VideoLookPreset {
        var preset = new
        let background = new.look.frame.background
        // A look that still shows this preset's own picture keeps that file.
        let keepsPicture = background.kind == .image && background.imageName != nil
            && old.flatMap(pictureURL)?.lastPathComponent == background.imageName
        if !keepsPicture {
            preset.look.setBackgroundPicture(background.kind == .image ? try picture.flatMap(copyPicture) : nil)
        }
        var presets = all()
        if let index = presets.firstIndex(where: { $0.id == preset.id }) { presets[index] = preset } else { presets.append(preset) }
        do { try store(presets) } catch {
            if !keepsPicture { removePicture(of: preset) }
            throw error
        }
        if !keepsPicture, let old { removePicture(of: old) }
        return preset
    }

    private func store(_ presets: [VideoLookPreset]) throws {
        defaults.set(try JSONEncoder().encode(presets), forKey: Self.defaultsKey)
        NotificationCenter.default.post(name: .videoLooksDidChange, object: nil)
    }

    // MARK: The look of new recordings

    var starting: VideoLookPreset? {
        get { preset(defaults.string(forKey: Self.startingKey).flatMap { UUID(uuidString: $0) }) }
        nonmutating set {
            if let newValue { defaults.set(newValue.id.uuidString, forKey: Self.startingKey) }
            else { defaults.removeObject(forKey: Self.startingKey) }
            NotificationCenter.default.post(name: .videoLooksDidChange, object: nil)
        }
    }

    // MARK: Pictures

    /// The preset's own copy of its background picture, if it shows one.
    func pictureURL(of preset: VideoLookPreset) -> URL? { picture(of: preset.look, in: folder) }

    /// A picture chosen in one recording is not in the folder of the next one,
    /// so the one of the look used last is kept here, for the next to start with.
    private var lastFolder: URL { folder.appendingPathComponent("Last", isDirectory: true) }

    func lastPicture(of look: VideoLook) -> URL? { picture(of: look, in: lastFolder) }

    /// - Parameter picture: Where it is now; nil when the look shows none.
    func keepLast(_ picture: URL?) {
        let files = FileManager.default
        guard let picture else { try? files.removeItem(at: lastFolder); return }
        let copy = lastFolder.appendingPathComponent(picture.lastPathComponent)
        guard !files.fileExists(atPath: copy.path) else { return }
        try? files.removeItem(at: lastFolder)
        try? files.createDirectory(at: lastFolder, withIntermediateDirectories: true)
        try? files.copyItem(at: picture, to: copy)
    }

    private func picture(of look: VideoLook, in folder: URL) -> URL? {
        let background = look.frame.background
        // The name may come from imported settings: never leave the folder.
        guard background.kind == .image, let name = background.imageName, !name.isEmpty,
              !name.contains("/"), name != ".", name != ".." else { return nil }
        let url = folder.appendingPathComponent(name)
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue ? url : nil
    }

    private func newPicture(extension ext: String) -> URL {
        folder.appendingPathComponent("look-\(UUID().uuidString.prefix(8)).\(ext.isEmpty ? "png" : ext.lowercased())")
    }

    /// - Returns: The copy's name, nil when there is no picture to copy.
    private func copyPicture(_ url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let copy = newPicture(extension: url.pathExtension)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: copy)
        return copy.lastPathComponent
    }

    private func removePicture(of preset: VideoLookPreset) {
        if let url = pictureURL(of: preset) { try? FileManager.default.removeItem(at: url) }
    }
}

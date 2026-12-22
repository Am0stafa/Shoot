import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A saved look as a file to pass on (`.shootlook`): JSON, with the background
/// picture inside it. Files come from anywhere, so a look read from one never
/// points at another file on this Mac: a picture that isn't in the file, or a
/// wallpaper this Mac doesn't have, becomes a gradient.
nonisolated struct VideoLookFile: Codable, Sendable {
    static let fileExtension = "shootlook"
    /// Raised when the meaning of something changes. A newer file still opens,
    /// as far as this version understands it.
    static let version = 1
    /// A larger file is refused unread.
    static let maxBytes = 40 << 20
    /// Longest side of an embedded picture; no export is larger.
    static let pictureSide = 4096
    static let maxPictureSide = 8192

    struct Picture: Codable, Equatable, Sendable {
        /// File name extension.
        var type: String
        var data: Data
    }

    var name: String
    var look: VideoLook
    var picture: Picture?

    /// - Parameter picture: The look's background picture. Reading and
    ///   encoding it takes a while: not for the main thread.
    init(name: String, look: VideoLook, picture url: URL?) {
        self.name = name
        self.look = look
        picture = look.frame.background.kind == .image ? url.flatMap(Self.embedded) : nil
        self.look.setBackgroundPicture(picture.map { "background." + $0.type })
    }

    // MARK: Reading and writing

    private enum CodingKeys: String, CodingKey { case format, version, name, look, picture }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // These two make it a look. Everything else may be damaged or missing.
        guard c.decode(.format, or: "") == Self.fileExtension else { throw VideoLookError.notALook }
        look = try c.decode(VideoLook.self, forKey: .look)
        name = c.decode(.name, or: "")
        picture = look.frame.background.kind == .image ? c.decodeOptional(.picture).flatMap(Self.checked) : nil
        look.setBackgroundPicture(picture.map { "background." + $0.type })
        if look.frame.background.kind == .wallpaper, !Self.isWallpaperOfThisMac(look.frame.background.imageName) {
            look.frame.background.kind = .gradient
            look.frame.background.imageName = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.fileExtension, forKey: .format)
        try c.encode(Self.version, forKey: .version)
        try c.encode(name, forKey: .name)
        try c.encode(look, forKey: .look)
        try c.encodeIfPresent(picture, forKey: .picture)
    }

    static func read(_ data: Data) throws -> VideoLookFile {
        do { return try JSONDecoder().decode(VideoLookFile.self, from: data) } catch { throw VideoLookError.notALook }
    }

    static func read(_ url: URL) throws -> VideoLookFile {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= maxBytes else { throw VideoLookError.notALook }
        return try read(Data(contentsOf: url))
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Only a file right inside the system's wallpaper folder.
    private static func isWallpaperOfThisMac(_ path: String?) -> Bool {
        guard let path else { return false }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isFolder: ObjCBool = false
        return url.deletingLastPathComponent().path == "/System/Library/Desktop Pictures"
            && FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue
    }

    // MARK: The picture

    /// The picture to embed, encoded anew: no larger than any export needs, and
    /// without the place, camera and names a photo carries.
    private static func embedded(_ url: URL) -> Picture? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = thumbnail(source, side: pictureSide) else { return nil }
        let type = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
        // Artwork stays sharp as PNG. Photos, and artwork too big for it, are JPEG.
        if type == .png || type == .tiff || type == .gif || type == .bmp,
           let data = encode(image, as: .png), data.count <= 8 << 20 { return Picture(type: "png", data: data) }
        return encode(image, as: .jpeg).map { Picture(type: "jpg", data: $0) }
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// An embedded picture if it is one, named for what it really is.
    private static func checked(_ picture: Picture) -> Picture? {
        guard let source = CGImageSourceCreateWithData(picture.data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              [.png, .jpeg, .heic, .webP].contains(type), let ext = type.preferredFilenameExtension,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              // A tiny file can claim to be a picture that fills all memory.
              (1...maxPictureSide).contains(width), (1...maxPictureSide).contains(height),
              thumbnail(source, side: 64) != nil else { return nil }
        return Picture(type: ext == "jpeg" ? "jpg" : ext, data: picture.data)
    }

    private static func thumbnail(_ source: CGImageSource, side: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                                        kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }
}

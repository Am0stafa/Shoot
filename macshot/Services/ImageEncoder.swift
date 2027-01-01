import Cocoa
import UniformTypeIdentifiers
import ImageIO
import WebP

/// Shared image encoding with user-configurable format, quality, and resolution.
enum ImageEncoder {

    enum Format: String, CaseIterable, Sendable {
        case png = "png"
        case jpeg = "jpeg"
        case heic = "heic"
        case webp = "webp"
        case avif = "avif"
        /// Only for a file that is saved on its own, see `SaveOptionsView`.
        case pdf = "pdf"

        nonisolated var fileExtension: String {
            switch self {
            case .png: return "png"
            case .jpeg: return "jpg"
            case .heic: return "heic"
            case .webp: return "webp"
            case .avif: return "avif"
            case .pdf: return "pdf"
            }
        }

        nonisolated var utType: UTType {
            switch self {
            case .png: return .png
            case .jpeg: return .jpeg
            case .heic: return .heic
            case .webp: return .webP
            case .avif: return UTType("public.avif") ?? .image
            case .pdf: return .pdf
            }
        }

        /// How many pixels a picture can have in one direction. ImageIO puts HEIC and AVIF together
        /// from tiles. A long scroll capture has more than the others can hold.
        nonisolated var longestSide: Int? {
            switch self {
            case .jpeg: return 65_535
            case .webp: return webPMaximumDimension
            case .png, .heic, .avif, .pdf: return nil
            }
        }

        nonisolated func holds(_ size: PictureSize) -> Bool { size.longSide <= longestSide ?? .max }

        nonisolated var hasQuality: Bool {
            switch self {
            case .png, .pdf: return false
            case .jpeg, .heic, .webp, .avif: return true
            }
        }

        nonisolated var displayName: String {
            switch self {
            case .png: return "PNG"
            case .jpeg: return "JPEG"
            case .heic: return "HEIC"
            case .webp: return "WebP"
            case .avif: return "AVIF"
            case .pdf: return "PDF"
            }
        }
    }

    static var format: Format {
        if let raw = UserDefaults.standard.string(forKey: "imageFormat"),
           let fmt = Format(rawValue: raw),
           isFormatAvailable(fmt) {
            return fmt
        }
        return .png
    }

    /// Lossy quality 0.0–1.0 (used for JPEG, HEIC, WebP, and AVIF)
    static var quality: CGFloat {
        if let q = UserDefaults.standard.object(forKey: "imageQuality") as? Double {
            return q.isFinite ? CGFloat(max(0.1, min(1.0, q))) : 0.85
        }
        return 0.85
    }

    /// Whether to downscale Retina (2x) screenshots to standard (1x) resolution.
    static var downscaleRetina: Bool {
        UserDefaults.standard.bool(forKey: "downscaleRetina")
    }

    static var fileExtension: String { format.fileExtension }
    static var utType: UTType { format.utType }

    /// The ones an image can have everywhere: in files, uploads and on the clipboard.
    nonisolated static var availableFormats: [Format] {
        Format.allCases.filter { isFormatAvailable($0) }
    }

    nonisolated static func isFormatAvailable(_ format: Format) -> Bool {
        switch format {
        case .png, .jpeg, .heic, .webp:
            return true
        case .pdf:
            return false
        case .avif:
            // Native ImageIO AVIF encode support is OS-provided. Keep the UI and
            // saved default gated so older supported macOS versions never expose
            // a format that cannot be written.
            guard #available(macOS 13.0, *) else { return false }
            let identifiers = CGImageDestinationCopyTypeIdentifiers() as NSArray
            return identifiers.contains("public.avif")
        }
    }

    /// Owns immutable pixels and settings from the instant the user requests
    /// output. AppKit stays on the main actor; encoding can run on a worker.
    struct PreparedImage: Sendable {
        let image: HistoryImageSnapshot.Image
        var format: Format
        let quality: CGFloat
        let downscaleRetina: Bool
        /// The size picked for this one file in the save panel.
        var outputSize: PictureSize?

        @MainActor init(_ source: NSImage) throws {
            image = try HistoryImageSnapshot.Image(source)
            format = ImageEncoder.format
            quality = ImageEncoder.quality
            downscaleRetina = ImageEncoder.downscaleRetina
            // Better another format than no file.
            if !format.holds(size) { format = .png }
        }

        /// What is written, in pixels.
        nonisolated var size: PictureSize {
            if let outputSize { return outputSize }
            let pixels = image.pixels
            guard downscaleRetina, Double(pixels.width) > image.pointSize.width,
                  Double(pixels.height) > image.pointSize.height else {
                return PictureSize(width: pixels.width, height: pixels.height)
            }
            // Clamp before converting to Int; malformed point sizes must not
            // trap, overflow a row stride or allocate an enormous bitmap.
            return PictureSize(width: max(1, Int(min(Double(pixels.width), image.pointSize.width))),
                               height: max(1, Int(min(Double(pixels.height), image.pointSize.height))))
        }

        nonisolated func pixelsForEncoding() throws -> CGImage {
            let pixels = image.pixels, size = size
            if size == PictureSize(width: pixels.width, height: pixels.height) { return pixels }
            return try HistoryImageSnapshot.Image.render(pixels, width: size.width, height: size.height)
        }

        /// `words`: what can be selected in a PDF.
        nonisolated func encode(words: [PDFImage.Word] = []) -> Data? {
            guard let pixels = try? pixelsForEncoding() else { return nil }
            return encode(pixels: pixels, words: words)
        }

        /// Pixel density of `pixels` (the output of `pixelsForEncoding`) at the
        /// capture's point size: 144 for a Retina capture, 72 once downscaled.
        nonisolated func dpi(for pixels: CGImage) -> Double {
            ImageEncoder.dpi(pixelWidth: pixels.width, pixelHeight: pixels.height, pointSize: image.pointSize)
        }

        nonisolated func encode(pixels: CGImage, words: [PDFImage.Word] = []) -> Data? {
            let dpi = dpi(for: pixels)
            // JPEG is the only output format without alpha. Matte every
            // translucent pixel (a shadow on a clear beautify canvas, a
            // window's rounded corners) onto white instead of leaving the
            // result to the OS encoder, which has written black.
            let pixels = format == .jpeg ? ImageEncoder.compositeOverWhite(pixels) : pixels
            switch format {
            case .png: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.png", lossyQuality: nil, dpi: dpi)
            case .jpeg: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.jpeg", lossyQuality: quality, dpi: dpi)
            case .heic: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.heic", lossyQuality: quality, dpi: dpi)
            case .avif: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.avif", lossyQuality: quality, dpi: dpi)
            // libwebp writes no resolution field; WebP readers assume 72.
            case .webp: return ImageEncoder.encodeWebP(cgImage: pixels, quality: quality)
            case .pdf: return PDFImage.data(pixels, dpi: dpi, words: words)
            }
        }
    }

    /// The resolution to tag an image with so DPI-aware apps (Keynote, Pages,
    /// Word, Mail, Preview at actual size) place it at its on-screen size:
    /// 72 per point, so 144 for a Retina capture, as macOS `screencapture`
    /// writes. Untagged, ImageIO writes 72 and a Retina capture pastes at
    /// twice its size. One value for both axes, from the longer side, where a
    /// pixel of rounding moves the ratio least. Clamped to 72–576 (1x–8x); a
    /// malformed point size gives 72.
    nonisolated static func dpi(pixelWidth: Int, pixelHeight: Int, pointSize: CGSize) -> Double {
        let width = Double(pointSize.width), height = Double(pointSize.height)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 72 }
        let ratio = width >= height ? Double(pixelWidth) / width : Double(pixelHeight) / height
        guard ratio.isFinite, ratio > 0 else { return 72 }
        return min(max(ratio * 72, 72), 576)
    }

    nonisolated static func dpi(for image: HistoryImageSnapshot.Image) -> Double {
        dpi(pixelWidth: image.pixels.width, pixelHeight: image.pixels.height, pointSize: image.pointSize)
    }

    static func encode(_ image: NSImage) -> Data? { encodeFile(image)?.data }

    /// The same with the ending of the file it belongs into: a picture that is too large for the
    /// configured format is a PNG.
    static func encodeFile(_ image: NSImage) -> (data: Data, fileExtension: String)? {
        guard let prepared = try? PreparedImage(image), let data = prepared.encode() else { return nil }
        return (data, prepared.format.fileExtension)
    }

    /// Encode WebP via Swift-WebP (libwebp).
    /// Uses a raw RGBA buffer: the library's NSImage path has a bug
    /// (assumes RGB stride and logical size instead of pixel size).
    nonisolated private static func encodeWebP(cgImage srcImage: CGImage, quality: CGFloat) -> Data? {
        let w = srcImage.width
        let h = srcImage.height
        // Refuse before allocating.
        guard w > 0, h > 0, Format.webp.holds(PictureSize(width: w, height: h)) else { return nil }
        let stride = w * 4
        let (byteCount, overflow) = stride.multipliedReportingOverflow(by: h)
        // Fallible allocation: a huge capture must fail the save, not the app.
        guard !overflow, let memory = calloc(byteCount, 1) else { return nil }
        defer { free(memory) }
        // libwebp stores no ICC profile, so every reader takes the values as
        // sRGB. Drawing into sRGB converts a Display P3 capture instead of
        // writing its P3 values, which read back washed out (#105, #384).
        // CGContext only draws premultiplied RGBA, but libwebp expects straight
        // alpha: without undoing it, semi-transparent edges encode darker.
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(
            data: memory, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: stride,
            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(srcImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = memory.bindMemory(to: UInt8.self, capacity: byteCount)
        unpremultiplyRGBA(UnsafeMutableBufferPointer(start: pixels, count: byteCount))

        let config = WebPEncoderConfig.preset(.picture, quality: Float(quality * 100))
        return try? WebPEncoder().encode(RGBA: pixels, config: config, originWidth: w, originHeight: h, stride: stride)
    }

    /// WebP cannot exceed 16383 px per side.
    nonisolated static let webPMaximumDimension = 16_383

    /// Converts premultiplied RGBA8 to straight alpha in place, rounding to nearest.
    nonisolated static func unpremultiplyRGBA(_ pixels: UnsafeMutableBufferPointer<UInt8>) {
        var index = 0
        while index + 3 < pixels.count {
            let alpha = Int(pixels[index + 3])
            if alpha > 0 && alpha < 255 {
                for channel in 0..<3 {
                    let value = (Int(pixels[index + channel]) * 255 + alpha / 2) / alpha
                    pixels[index + channel] = UInt8(min(255, value))
                }
            }
            index += 4
        }
    }

    static var jpegTransparencyWarning: String { L("JPEG has no transparency. Transparent areas will be white.") }

    /// Why a picture can't be saved in `format`, or nil when it can.
    static func sizeWarning(for format: Format, _ size: PictureSize) -> String? {
        guard !format.holds(size), let longest = format.longestSide else { return nil }
        return String(format: L("%@ can't hold more than %@ pixels in one direction. Choose a smaller size or another format."),
                      format.displayName, NumberFormatter.localizedString(from: longest as NSNumber, number: .decimal))
    }

    /// Whether anything can be seen through `image`, even faintly.
    nonisolated static func isSeeThrough(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let data = context.data else { return false }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (0..<image.height).contains { row in
            UnsafeRawBufferPointer(start: data + row * context.bytesPerRow, count: image.width).contains { $0 != 255 }
        }
    }

    /// Composite onto opaque white. JPEG stores no alpha, and unmatted
    /// transparent pixels can encode as black. Opaque images pass through.
    nonisolated static func compositeOverWhite(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return image }
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    /// Generic CGImageDestination encoder — embeds the source color profile.
    /// The CGImage already carries its display's ICC profile (e.g. Display P3).
    /// CGImageDestination embeds it automatically — no pixel conversion needed.
    /// `dpi` tags the resolution (see `dpi(pixelWidth:pixelHeight:pointSize:)`).
    nonisolated static func encodeWithCGImageDestination(cgImage: CGImage, type: String, lossyQuality: CGFloat?,
                                                         pngFilter: Int? = nil, dpi: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, type as CFString, 1, nil) else { return nil }

        var properties: [String: Any] = [:]
        if let q = lossyQuality {
            properties[kCGImageDestinationLossyCompressionQuality as String] = q
        }
        if let dpi {
            properties[kCGImagePropertyDPIWidth as String] = dpi
            properties[kCGImagePropertyDPIHeight as String] = dpi
        }

        if let pngFilter, type == "public.png" {
            properties[kCGImagePropertyPNGDictionary as String] = [
                kCGImagePropertyPNGCompressionFilter as String: pngFilter,
            ]
        }
        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    // MARK: - Clipboard

    private nonisolated static let clipboardGeneration = ClipboardCopyGeneration()

    /// How many copies were asked for since launch, finished or not.
    nonisolated static var copiesStarted: Int { clipboardGeneration.current }

    /// No file URL: it points into our sandbox, which Teams/RDP/web apps prefer but can't read (#309, #393).
    /// Opt-in: also offer the configured format (e.g. AVIF) to apps that read it (#373).
    static var clipboardIncludesImageFormat: Bool {
        UserDefaults.standard.bool(forKey: "clipboardIncludesImageFormat")
    }

    @MainActor static func copyToClipboard(_ image: NSImage,
                                          pasteboard: NSPasteboard = .general,
                                          completion: ((Bool) -> Void)? = nil) {
        let generation = clipboardGeneration.beginCopy()
        let changeCount = pasteboard.changeCount
        // NSPasteboard isn't Sendable; the worker carries only its name.
        let pasteboardName = pasteboard.name
        let includeFormat = clipboardIncludesImageFormat
        guard let prepared = try? PreparedImage(image) else { completion?(false); return }

        DispatchQueue.global(qos: .userInitiated).async {
            // Repeated copies supersede queued jobs before they allocate encoders.
            guard clipboardGeneration.isCurrent(generation) else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let representations = clipboardRepresentations(for: prepared, includeConfiguredFormat: includeFormat)
            DispatchQueue.main.async {
                let pasteboard = NSPasteboard(name: pasteboardName)
                guard !representations.isEmpty, clipboardGeneration.isCurrent(generation),
                      pasteboard.changeCount == changeCount else { completion?(false); return }
                writeImagePasteboard(pasteboard, representations: representations)
                completion?(true)
            }
        }
    }

    /// Pasteboard flavors in preference order. PNG and TIFF are always present
    /// so apps that only read those (Teams, browsers, RDP) keep working; the
    /// configured format goes first when opted in so apps that read it get the
    /// smaller file. Returns nothing only if PNG encoding fails.
    nonisolated static func clipboardRepresentations(for prepared: PreparedImage,
                                                     includeConfiguredFormat: Bool) -> [(type: NSPasteboard.PasteboardType, data: Data)] {
        guard let pixels = try? prepared.pixelsForEncoding() else { return [] }
        let includesExtra = includeConfiguredFormat && prepared.format != .png
        let dpi = prepared.dpi(for: pixels)
        let results = ClipboardEncodingResults()
        // The formats are independent and consume the same frozen pixels.
        // Publish once all encoders finish, retaining the established flavor order.
        DispatchQueue.concurrentPerform(iterations: includesExtra ? 3 : 2) { index in
            let data: Data?
            switch index {
            case 0: data = encodeClipboardPNG(pixels, dpi: dpi)
            case 1: data = encodeWithCGImageDestination(cgImage: pixels, type: "public.tiff", lossyQuality: nil, dpi: dpi)
            default: data = prepared.encode(pixels: pixels)
            }
            results.store(data, at: index)
        }
        guard let pngData = results.data(at: 0) else { return [] }
        var representations: [(type: NSPasteboard.PasteboardType, data: Data)] = []
        if includesExtra, let data = results.data(at: 2) {
            representations.append((NSPasteboard.PasteboardType(prepared.format.utType.identifier), data))
        }
        representations.append((.png, pngData))
        if let tiffData = results.data(at: 1) { representations.append((.tiff, tiffData)) }
        return representations
    }

    /// Limit filter search to vertical and horizontal prediction. UP alone
    /// compresses projected paper poorly; UP plus SUB keeps that case fast
    /// while preserving every pixel and the color profile.
    /// File saves retain their existing compression policy.
    nonisolated static func encodeClipboardPNG(_ pixels: CGImage, dpi: Double? = nil) -> Data? {
        encodeWithCGImageDestination(cgImage: pixels, type: "public.png", lossyQuality: nil,
                                     pngFilter: Int(IMAGEIO_PNG_FILTER_UP | IMAGEIO_PNG_FILTER_SUB), dpi: dpi)
    }

    private nonisolated final class ClipboardEncodingResults: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int: Data] = [:]

        func store(_ data: Data?, at index: Int) {
            lock.lock()
            defer { lock.unlock() }
            values[index] = data
        }

        func data(at index: Int) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            return values[index]
        }
    }

    /// Queue and main-actor checks share only this locked counter.
    private nonisolated final class ClipboardCopyGeneration: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func beginCopy() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }

        var current: Int { lock.withLock { value } }

        func isCurrent(_ generation: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return generation == value
        }
    }

    static func writeImagePasteboard(
        _ pasteboard: NSPasteboard,
        representations: [(type: NSPasteboard.PasteboardType, data: Data)]
    ) {
        // declareTypes clears the pasteboard itself. A clearContents() before it
        // counts as a second change, and clipboard managers that watch
        // changeCount recorded every copy twice (#483).
        pasteboard.declareTypes(representations.map(\.type), owner: nil)
        for representation in representations {
            pasteboard.setData(representation.data, forType: representation.type)
        }
    }
}

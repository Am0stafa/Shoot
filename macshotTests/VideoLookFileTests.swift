import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Looks passed on as files, which can come from anyone.
final class VideoLookFileTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    // MARK: Every setting

    /// `json` with every switch flipped and every number moved off its value,
    /// settings that don't exist yet when this is written included. A number at
    /// one end of its range can only move away from it, so there are two ways.
    private func changed(_ json: Any, up: Bool) -> Any {
        switch json {
        case let object as [String: Any]: return object.mapValues { changed($0, up: up) }
        case let list as [Any]: return list.map { changed($0, up: up) }
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return !number.boolValue
        case let number as NSNumber:
            let value = number.doubleValue, isWhole = value == value.rounded()
            if up { return isWhole ? value + 1 : value * 1.03 }
            return value == 0 ? 0.01 : isWhole && abs(value) >= 2 ? value - 1 : value * 0.97
        default: return json
        }
    }

    /// Fails for a stored setting that is never written down.
    private func assertStored(_ value: Any, in json: Any?, _ path: String) {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            if let wrapped = mirror.children.first?.value { assertStored(wrapped, in: json, path) }
            return
        }
        guard mirror.displayStyle == .struct, !mirror.children.isEmpty, let object = json as? [String: Any] else { return }
        for child in mirror.children {
            guard let label = child.label else { continue }
            let mirrored = Mirror(reflecting: child.value)
            if mirrored.displayStyle == .optional, mirrored.children.isEmpty { continue }
            XCTAssertNotNil(object[label], "\(path).\(label) is not in the file")
            assertStored(child.value, in: object[label], "\(path).\(label)")
        }
    }

    func testEverySettingSurvivesAFile() throws {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(VideoLookFixture.look))
        assertStored(VideoLookFixture.look, in: json, "look")
        /// The settings that didn't keep the value they were given.
        func lost(up: Bool) throws -> Set<String> {
            let asked = try JSONSerialization.data(withJSONObject: changed(json, up: up))
            let look = try JSONDecoder().decode(VideoLook.self, from: asked)
            XCTAssertNotEqual(look, VideoLookFixture.look)
            let read = try VideoLookFile.read(VideoLookFile(name: "Brand", look: look, picture: nil).encoded())
            XCTAssertEqual(read.look, look)
            XCTAssertEqual(read.name, "Brand")
            XCTAssertNil(read.picture)
            let after = leaves(try JSONSerialization.jsonObject(with: JSONEncoder().encode(read.look)), "look")
            return Set(leaves(try JSONSerialization.jsonObject(with: asked), "look").filter { after[$0.key] != $0.value }.keys)
        }
        let dropped = try lost(up: false).intersection(lost(up: true))
        // A gradient has nothing behind it, so its colors are always opaque.
        XCTAssertEqual(dropped.filter { !($0.contains(".stops.") && $0.hasSuffix(".color.a")) }, [])
    }

    private func leaves(_ json: Any, _ path: String) -> [String: String] {
        if let object = json as? [String: Any] {
            return object.reduce(into: [:]) { $0.merge(leaves($1.value, "\(path).\($1.key)")) { a, _ in a } }
        }
        if let list = json as? [Any] {
            return list.enumerated().reduce(into: [:]) { $0.merge(leaves($1.element, "\(path).\($1.offset)")) { a, _ in a } }
        }
        // Written and read again, a number may print with other last digits.
        return [path: (json as? NSNumber).map { String(format: "%.9g", $0.doubleValue) } ?? "\(json)"]
    }

    // MARK: Pictures

    private var pictureLook: VideoLook {
        var look = VideoLookFixture.look
        look.frame.background.kind = .image
        look.frame.background.imageName = "background-1.png"
        return look
    }

    private func image(_ data: Data) throws -> (image: CGImage, properties: [CFString: Any]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return (try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)),
                try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]))
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height))
        return bytes
    }

    func testThePictureTravelsInTheFile() throws {
        let picture = try VideoLookFixture.picture(at: directory.appendingPathComponent("take/background-1.png"))
        let url = directory.appendingPathComponent("Brand.shootlook")
        try VideoLookFile(name: "Brand", look: pictureLook, picture: picture).encoded().write(to: url)
        try FileManager.default.removeItem(at: picture.deletingLastPathComponent())

        let read = try VideoLookFile.read(url)
        let scratch = try ScratchDefaults.make(prefix: "macshot-looks-tests")
        defer { ScratchDefaults.discard(scratch.name) }
        let presets = VideoLookPresets(defaults: scratch.defaults, folder: directory.appendingPathComponent("VideoLooks"))
        let preset = try presets.add(read, fallbackName: "")
        XCTAssertEqual(preset.look.frame.background.kind, .image)
        let kept = try image(Data(contentsOf: XCTUnwrap(presets.pictureURL(of: preset)))).image
        XCTAssertEqual([kept.width, kept.height], [40, 20])
        XCTAssertEqual(try pixel(kept, x: 5, y: 10), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(kept, x: 35, y: 10), [0, 0, 255, 255])
        var expected = pictureLook
        expected.frame.background.imageName = preset.look.frame.background.imageName
        XCTAssertEqual(preset.look, expected)
    }

    func testPhotosLeaveWhereTheyWereTakenBehind() throws {
        let photo = try VideoLookFixture.picture(at: directory.appendingPathComponent("photo.jpg"), type: .jpeg, properties: [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 30.04, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 31.24, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Camera"],
        ])
        XCTAssertNotNil(try image(Data(contentsOf: photo)).properties[kCGImagePropertyGPSDictionary])
        let picture = try XCTUnwrap(VideoLookFile(name: "", look: pictureLook, picture: photo).picture)
        XCTAssertEqual(picture.type, "jpg")
        let properties = try image(picture.data).properties
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertNil((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel])
    }

    func testLargePicturesAreMadeSmaller() throws {
        let wide = try VideoLookFixture.picture(at: directory.appendingPathComponent("wide.png"), width: 5000, height: 50)
        let picture = try XCTUnwrap(VideoLookFile(name: "", look: pictureLook, picture: wide).picture)
        XCTAssertEqual(try image(picture.data).image.width, VideoLookFile.pictureSide)
    }

    func testAnEmbeddedPictureThatIsNoneFallsBackToTheGradient() throws {
        let huge = try VideoLookFixture.picture(at: directory.appendingPathComponent("huge.png"), width: VideoLookFile.maxPictureSide + 1, height: 1)
        for data in [Data(), Data("no picture".utf8), try Data(contentsOf: huge)] {
            var file = VideoLookFile(name: "Brand", look: pictureLook, picture: nil)
            file.look = pictureLook
            file.picture = .init(type: "png", data: data)
            let read = try VideoLookFile.read(file.encoded())
            XCTAssertNil(read.picture)
            XCTAssertEqual(read.look.frame.background.kind, .gradient)
            XCTAssertEqual(read.look.cursor, pictureLook.cursor, "the rest still counts")
        }
        // What the file calls its picture never becomes part of a path.
        var file = VideoLookFile(name: "Brand", look: pictureLook, picture: nil)
        file.look = pictureLook
        file.picture = .init(type: "/../../evil.sh", data: try Data(contentsOf: VideoLookFixture.picture(at: directory.appendingPathComponent("ok.png"))))
        XCTAssertEqual(try VideoLookFile.read(file.encoded()).picture?.type, "png")
    }

    // MARK: Files from elsewhere

    private func read(_ json: String) throws -> VideoLookFile { try VideoLookFile.read(Data(json.utf8)) }

    func testOtherFilesAreRefused() throws {
        for json in ["", "not json", "[]", "{}", #"{"look": {}}"#, #"{"format": "something-else", "look": {}}"#, #"{"format": "shootlook"}"#,
                     #"{"format": "shootlook", "look": 5}"#] {
            XCTAssertThrowsError(try read(json), json) { XCTAssertEqual($0 as? VideoLookError, .notALook) }
        }
        let whole = try VideoLookFile(name: "Brand", look: VideoLookFixture.look, picture: nil).encoded()
        XCTAssertThrowsError(try VideoLookFile.read(whole.prefix(whole.count / 2))) { XCTAssertEqual($0 as? VideoLookError, .notALook) }
        XCTAssertThrowsError(try VideoLookFile.read(directory)) { XCTAssertEqual($0 as? VideoLookError, .notALook) }

        let large = directory.appendingPathComponent("large.shootlook")
        try whole.write(to: large)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(VideoLookFile.maxBytes) + 1)
        try handle.close()
        XCTAssertThrowsError(try VideoLookFile.read(large)) { XCTAssertEqual($0 as? VideoLookError, .notALook) }
    }

    func testDamagedAndNewerFilesKeepWhatIsUnderstood() throws {
        let file = try read("""
            {"format": "shootlook", "version": 99, "future": {"a": [1]}, "name": "Brand",
             "look": {"frame": {"enabled": true, "padding": 1e300, "shadow": "dark", "cornerRadius": 30, "lens": 4},
                      "cursor": {"clickEffect": "fireworks", "size": 2.5}, "hologram": {}}}
            """)
        XCTAssertEqual(file.name, "Brand")
        XCTAssertTrue(file.look.frame.enabled)
        XCTAssertEqual(file.look.frame.padding, VideoFrameStyle.paddingRange.upperBound)
        XCTAssertEqual(file.look.frame.shadow, VideoLook().frame.shadow)
        XCTAssertEqual(file.look.frame.cornerRadius, 30)
        XCTAssertEqual(file.look.cursor.clickEffect, VideoLook().cursor.clickEffect)
        XCTAssertEqual(file.look.cursor.size, 2.5)
    }

    func testALookNeverPointsAtAnotherFile() throws {
        func background(_ kind: String, _ name: String) throws -> VideoBackgroundStyle {
            try read(#"{"format": "shootlook", "look": {"frame": {"background": {"kind": "\#(kind)", "imageName": "\#(name)"}}}}"#).look.frame.background
        }
        for name in ["/etc/hosts", "../background.png", "background.png", "/System/Library/Desktop Pictures/../../../etc/hosts",
                     "/System/Library/Desktop Pictures", "/System/Library/Desktop Pictures/not there.heic", ""] {
            for kind in ["image", "wallpaper"] {
                let background = try background(kind, name)
                XCTAssertEqual(background.kind, .gradient, "\(kind) \(name)")
                XCTAssertNil(background.imageName, "\(kind) \(name)")
            }
            XCTAssertNil(try background("color", name).imageName, name)
        }
        // A wallpaper of this Mac is fine: everyone has the same ones.
        if let wallpaper = VideoWallpapers.all.first {
            let background = try background("wallpaper", wallpaper.path)
            XCTAssertEqual(background.kind, .wallpaper)
            XCTAssertEqual(background.imageName, wallpaper.path)
        }
    }
}

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Looks and pictures for the tests of saved looks.
enum VideoLookFixture {
    /// Differs from the standard look in every part, and has every optional
    /// setting set.
    static var look: VideoLook {
        var look = VideoLook()
        look.frame.enabled = true
        look.frame.aspect = .square
        look.frame.paddingSides = VideoFramePadding(top: 0.2, left: 0.3, bottom: -0.1, right: 0)
        look.frame.border = true
        look.frame.borderColor = VideoRGBA(0.2, 0.4, 0.6, 0.8)
        look.frame.background.gradientID = VideoCustomGradient.id
        look.frame.background.customGradient = VideoCustomGradient(kind: .radial, angle: 30, stops: [
            .init(VideoRGBA(0.9, 0.1, 0.2), at: 0.1), .init(VideoRGBA(0.2, 0.8, 0.3), at: 0.4), .init(VideoRGBA(0.1, 0.2, 0.7), at: 0.9),
        ])
        look.cursor.appearance = .dot
        look.cursor.clickEffect = .pulse
        look.cursor.rightClickColor = VideoRGBA(0.9, 0.6, 0.1, 0.7)
        look.keystrokes.position = .topLeft
        look.camera.shape = .vertical
        look.camera.position = .topRight
        look.camera.spot = CGPoint(x: 0.3, y: 0.7)
        look.camera.zoom = 1.5
        look.camera.background = .blur
        look.captions.position = .topCenter
        // As small as it can be.
        look.captions.fontSize = 16
        return look
    }

    /// Red on the left, blue on the right.
    @discardableResult
    static func picture(at url: URL, type: UTType = .png, width: Int = 40, height: Int = 20, properties: [CFString: Any] = [:]) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
}

final class VideoLookPresetsTests: XCTestCase {
    private var presets: VideoLookPresets!
    private var suite = ""
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let scratch = try ScratchDefaults.make(prefix: "macshot-looks-tests")
        suite = scratch.name
        presets = VideoLookPresets(defaults: scratch.defaults, folder: directory.appendingPathComponent("VideoLooks"))
    }

    override func tearDownWithError() throws {
        ScratchDefaults.discard(suite)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Names in the folder that holds the presets' pictures.
    private var pictures: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: presets.folder.path)) ?? []).sorted() }

    private func pictureLook(_ name: String) -> VideoLook {
        var look = VideoLookFixture.look
        look.frame.background.kind = .image
        look.frame.background.imageName = name
        return look
    }

    // MARK: The list

    func testSavingUnderTheSameNameReplacesInPlace() throws {
        let first = try presets.save(name: "  Demo  ", look: VideoLook())
        try presets.save(name: "Social", look: VideoLook())
        try presets.save(name: "demo", look: VideoLookFixture.look)
        XCTAssertEqual(presets.all().map(\.name), ["demo", "Social"])
        XCTAssertEqual(presets.all().first?.look, VideoLookFixture.look)
        XCTAssertEqual(presets.all().first?.id, first.id, "recordings that use it still find it")
    }

    func testNamesThatDontWork() throws {
        XCTAssertThrowsError(try presets.save(name: " \n ", look: VideoLook())) { XCTAssertEqual($0 as? VideoLookError, .noName) }
        XCTAssertTrue(presets.all().isEmpty)
        let long = try presets.save(name: String(repeating: "x", count: 200), look: VideoLook())
        XCTAssertEqual(long.name.count, VideoLookPresets.maxNameLength)

        let demo = try presets.save(name: "Demo", look: VideoLook())
        XCTAssertThrowsError(try presets.rename(demo.id, to: long.name.uppercased())) { XCTAssertEqual($0 as? VideoLookError, .nameTaken) }
        XCTAssertThrowsError(try presets.rename(demo.id, to: "")) { XCTAssertEqual($0 as? VideoLookError, .noName) }
        XCTAssertThrowsError(try presets.rename(UUID(), to: "New")) { XCTAssertEqual($0 as? VideoLookError, .gone) }
        try presets.rename(demo.id, to: "DEMO")
        XCTAssertEqual(presets.preset(demo.id)?.name, "DEMO", "its own name in other capitals is free")
    }

    func testDeletingTheLookOfNewRecordings() throws {
        let a = try presets.save(name: "A", look: VideoLook()), b = try presets.save(name: "B", look: VideoLook())
        presets.starting = a
        try presets.rename(a.id, to: "C")
        XCTAssertEqual(presets.starting?.name, "C", "a rename keeps it")
        try presets.delete(b.id)
        XCTAssertEqual(presets.starting?.id, a.id)
        try presets.delete(a.id)
        XCTAssertNil(presets.starting)
        XCTAssertTrue(presets.all().isEmpty)
    }

    func testADamagedListKeepsWhatCanBeRead() throws {
        presets.defaults.set(Data("not json".utf8), forKey: VideoLookPresets.defaultsKey)
        XCTAssertTrue(presets.all().isEmpty)
        // One entry is no look, one has no id, one has a value of another type.
        let list = #"[7, {"name": "Old", "look": {"frame": {"padding": 0.2}}}, {"name": "Odd", "look": {"frame": {"padding": "much", "shadow": 0.1}}}]"#
        presets.defaults.set(Data(list.utf8), forKey: VideoLookPresets.defaultsKey)
        XCTAssertEqual(presets.all().map(\.name), ["Old", "Odd"])
        XCTAssertEqual(presets.all()[0].look.frame.padding, 0.2)
        XCTAssertEqual(presets.all()[1].look.frame.shadow, 0.1)
        XCTAssertEqual(presets.all()[1].look.frame.padding, VideoLook().frame.padding)
        // Read again it is the same preset, so it can be renamed or deleted.
        let id = presets.all()[0].id
        try presets.rename(id, to: "New")
        XCTAssertEqual(presets.preset(id)?.name, "New")
        XCTAssertNotEqual(presets.all()[0].id, presets.all()[1].id)
    }

    // MARK: Pictures

    func testAPictureOutlivesItsProjectAndGoesWithThePreset() throws {
        let project = directory.appendingPathComponent("take")
        let picture = try VideoLookFixture.picture(at: project.appendingPathComponent("background-1.png"))
        let data = try Data(contentsOf: picture)
        let brand = try presets.save(name: "Brand", look: pictureLook("background-1.png"), picture: picture)
        try FileManager.default.removeItem(at: project)
        let kept = try XCTUnwrap(presets.pictureURL(of: XCTUnwrap(presets.preset(brand.id))))
        XCTAssertEqual(try Data(contentsOf: kept), data)

        // Another change of the same look keeps the file; another picture replaces it.
        var look = brand.look
        look.frame.padding = 0.3
        XCTAssertEqual(presets.pictureURL(of: try presets.update(brand.id, look: look, picture: kept)), kept)
        XCTAssertEqual(pictures, [kept.lastPathComponent])
        let other = try VideoLookFixture.picture(at: directory.appendingPathComponent("other.jpg"), type: .jpeg)
        let updated = try presets.update(brand.id, look: pictureLook("other.jpg"), picture: other)
        XCTAssertEqual(pictures, [try XCTUnwrap(presets.pictureURL(of: updated)).lastPathComponent])
        XCTAssertNotEqual(pictures, [kept.lastPathComponent])

        try presets.delete(brand.id)
        XCTAssertEqual(pictures, [])
    }

    func testAMissingPictureBecomesTheGradient() throws {
        let gone = directory.appendingPathComponent("gone.png")
        let preset = try presets.save(name: "Brand", look: pictureLook("gone.png"), picture: gone)
        XCTAssertEqual(preset.look.frame.background.kind, .gradient)
        XCTAssertNil(preset.look.frame.background.imageName)
        XCTAssertNotNil(preset.look.frame.background.shownCustomGradient, "the gradient picked before it")
    }

    /// Settings can be imported, so the list may name anything.
    func testPictureNamesNeverLeaveTheFolder() throws {
        try VideoLookFixture.picture(at: directory.appendingPathComponent("secret.png"))
        presets.keepLast(directory.appendingPathComponent("secret.png"))
        for name in ["../secret.png", "/etc/hosts", "..", ".", "", "Last"] {
            XCTAssertNil(presets.pictureURL(of: VideoLookPreset(name: "Brand", look: pictureLook(name))), name)
        }
    }

    func testTheLastUsedPictureIsKeptAlone() throws {
        let a = try VideoLookFixture.picture(at: directory.appendingPathComponent("take/a.png"))
        let b = try VideoLookFixture.picture(at: directory.appendingPathComponent("take/b.png"))
        presets.keepLast(a)
        presets.keepLast(b)
        XCTAssertNil(presets.lastPicture(of: pictureLook("a.png")))
        XCTAssertNotNil(presets.lastPicture(of: pictureLook("b.png")))
        presets.keepLast(nil)
        XCTAssertNil(presets.lastPicture(of: pictureLook("b.png")))
    }

    // MARK: From files

    func testImportedLooksGetNamesOfTheirOwn() throws {
        let file = VideoLookFile(name: "Brand", look: VideoLookFixture.look, picture: nil)
        XCTAssertEqual(try (0..<3).map { _ in try presets.add(file, fallbackName: "x").name }, ["Brand", "Brand 2", "Brand 3"])
        XCTAssertEqual(try presets.add(VideoLookFile(name: " ", look: VideoLook(), picture: nil), fallbackName: "From Ana").name, "From Ana")
        let long = VideoLookFile(name: String(repeating: "x", count: 100), look: VideoLook(), picture: nil)
        try presets.add(long, fallbackName: "x")
        let second = try presets.add(long, fallbackName: "x").name
        XCTAssertEqual(second.count, VideoLookPresets.maxNameLength)
        XCTAssertTrue(second.hasSuffix("x 2"))
        XCTAssertEqual(presets.all().count, 6)
    }
}

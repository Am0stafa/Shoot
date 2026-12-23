import Cocoa
import XCTest

/// "Keep pins after restart". The next start of macshot is another board over
/// the same folder.
@MainActor
final class PinStoreTests: XCTestCase {
    private let display = PinWindowTests.display
    private var folder: URL!
    private var realDisplays: (() -> [NSRect])!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("macshot-pins-\(UUID().uuidString)/Pins")
        realDisplays = PinWindowController.displays
        PinWindowController.displays = { [PinWindowTests.display] }
        keepPins(true)
    }

    override func tearDownWithError() throws {
        keepPins(nil)
        PinWindowController.displays = realDisplays
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    private func keepPins(_ keep: Bool?) {
        if let keep {
            UserDefaults.standard.set(keep, forKey: "keepPinsAfterRestart")
        } else {
            UserDefaults.standard.removeObject(forKey: "keepPinsAfterRestart")
        }
    }

    /// macshot starts, `body` happens, and it quits.
    private func run(_ body: (PinBoard) async throws -> Void) async throws {
        let board = PinBoard(store: PinStore(folder: folder))
        await board.restorePins()
        defer {
            for pin in board.pins {
                pin.delegate = nil
                pin.close()
            }
        }
        try await body(board)
        await board.waitUntilIdle()
    }

    private func pin(_ width: Int = 300, age: Double = 0) -> PinWindowController {
        PinWindowController(image: ImageProbe.quadrantImage(width: width, height: 200),
                            createdAt: Date(timeIntervalSinceReferenceDate: 1000 - age))
    }

    private func files() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    private func files(of ids: [UUID]) -> Set<String> {
        Set(ids.flatMap { [$0.uuidString + ".png", $0.uuidString + ".json"] })
    }

    private func url(_ id: UUID, _ type: String) -> URL { folder.appendingPathComponent("\(id.uuidString).\(type)") }

    private func frame(of pin: PinWindowController) throws -> NSRect { try XCTUnwrap(pin.window).frame }

    /// What was put on the main queue before this has happened.
    private func nextTurn() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    private func choose(_ title: String, on board: PinBoard) throws {
        let item = try XCTUnwrap(board.makeMenuItem().submenu?.items.first { $0.title == title })
        _ = try XCTUnwrap(item.target as? NSObject).perform(try XCTUnwrap(item.action), with: item)
    }

    // MARK: - There and back

    func testAPinComesBackAsItWasLeft() async throws {
        let image = ImageProbe.quadrantImage(width: 400, height: 200)
        image.size = NSSize(width: 200, height: 100)
        var frame = NSRect.zero, record: PinRecord?
        try await run { board in
            board.add(PinWindowController(image: image))
            let pin = board.pins[0]
            pin.zoom(by: 1.37, around: pin.geometry.origin)
            pin.move(to: NSPoint(x: display.minX + 30, y: display.minY + 41))
            pin.setOptions(PinOptions(opacity: 0.6, isLocked: true, isHiddenFromCaptures: true))
            frame = try self.frame(of: pin)
            record = pin.record
        }
        try await run { board in
            XCTAssertEqual(board.pins.count, 1)
            let pin = try XCTUnwrap(board.pins.first)
            XCTAssertEqual(try self.frame(of: pin), frame)
            XCTAssertEqual(pin.record, record)
            XCTAssertEqual(pin.options, PinOptions(opacity: 0.6, isLocked: true, isHiddenFromCaptures: true))
            XCTAssertTrue(pin.isOnScreen)

            XCTAssertEqual(pin.image.size, image.size, "a Retina picture stays one")
            XCTAssertEqual(pin.image.backingCGImage?.width, 400)
            for (x, y) in [(10, 10), (390, 10), (10, 190), (390, 190)] {
                XCTAssertEqual(ImageProbe.pixelColor(pin.image, x: x, y: y), ImageProbe.pixelColor(image, x: x, y: y))
            }
        }
    }

    func testAPinThatWasPutAwayStaysAway() async throws {
        try await run { board in
            board.add(pin())
            try choose("Hide All", on: board)
        }
        try await run { board in
            XCTAssertEqual(board.pins.map(\.isOnScreen), [false])
            try choose("Show All", on: board)
            XCTAssertEqual(board.pins.map(\.isOnScreen), [true])
        }
        try await run { board in XCTAssertEqual(board.pins.map(\.isOnScreen), [true]) }
    }

    /// A capture that runs at that moment is told like any other, and a take
    /// through `show`.
    func testARestoredPinGoesThroughTheSameDoor() async throws {
        try await run { board in
            board.add(pin())
            board.pins[0].setOptions(PinOptions(isHiddenFromCaptures: true))
        }
        var shown: [NSWindow] = []
        let board = PinBoard(show: { shown.append($0); $0.orderFrontRegardless() }, store: PinStore(folder: folder))
        board.captureStarts()
        await board.restorePins()
        XCTAssertEqual(board.pins.map(\.isOnScreen), [false], "it would be in the picture")
        XCTAssertEqual(shown, [])
        board.captureEnded()
        XCTAssertEqual(board.pins.map(\.isOnScreen), [true])
        XCTAssertEqual(shown, board.pins.map(\.window))
        board.pins.forEach { $0.close() }
        await board.waitUntilIdle()
    }

    // MARK: - What is on disk

    func testNothingIsKeptUnlessTheUserAsksForIt() async throws {
        keepPins(nil)
        try await run { board in
            board.add(pin())
            board.pins[0].move(to: display.origin)
            await board.waitUntilIdle()
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

            // The checkbox is about the pins that are there, too.
            keepPins(true)
            await nextTurn()
            await board.waitUntilIdle()
            XCTAssertEqual(files(), files(of: board.pins.map(\.id)))
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)

            keepPins(false)
            await nextTurn()
            await board.waitUntilIdle()
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
            XCTAssertTrue(board.pins[0].isOnScreen)
        }
    }

    func testPicturesOfTheLastRunGoIfTheyAreNotWantedAnyMore() async throws {
        try await run { board in board.add(pin()) }
        XCTAssertEqual(files().count, 2)
        keepPins(false)
        try await run { board in XCTAssertTrue(board.pins.isEmpty) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testTheFilesOfAPinGoWithIt() async throws {
        try await run { board in
            for _ in 0..<3 { board.add(pin()) }
            await board.waitUntilIdle()
            XCTAssertEqual(files().count, 6)
            board.pins[0].close()
            await board.waitUntilIdle()
            XCTAssertEqual(files(), files(of: board.pins.map(\.id)))
            try choose("Close All", on: board)
            await board.waitUntilIdle()
            XCTAssertEqual(files(), [])
        }
        try await run { board in XCTAssertTrue(board.pins.isEmpty) }
    }

    func testOnlyTheNewestPinsAreKept() async throws {
        let limit = PinStore.maximumPins
        var newest: [UUID] = []
        try await run { board in
            // The oldest comes last, so that it isn't about their order.
            for age in 0..<limit + 2 { board.add(pin(40, age: Double(age))) }
            await board.waitUntilIdle()
            XCTAssertEqual(board.pins.count, limit + 2, "all of them stay on the screen")
            XCTAssertEqual(files(), files(of: board.pins.prefix(limit).map(\.id)))

            board.pins[3].close()
            newest = board.pins.prefix(limit).map(\.id)
        }
        XCTAssertEqual(files(), files(of: newest), "the next one moved up")
        try await run { board in XCTAssertEqual(board.pins.map(\.id), newest.reversed(), "the newest is on top") }
    }

    /// The last step of a drag is written a moment later, unless macshot
    /// quits.
    func testQuitWaitsForWhatIsNotWrittenYet() async throws {
        try await run { board in
            board.add(pin())
            XCTAssertTrue(board.hasPendingWrites)
            await board.waitUntilIdle()
            XCTAssertFalse(board.hasPendingWrites)

            let pin = board.pins[0]
            pin.move(to: NSPoint(x: display.minX + 7, y: display.minY + 8))
            XCTAssertTrue(board.hasPendingWrites)
            await board.waitUntilIdle()
            XCTAssertFalse(board.hasPendingWrites)
            XCTAssertEqual(try JSONDecoder().decode(PinRecord.self, from: Data(contentsOf: url(pin.id, "json"))), pin.record)
        }
    }

    func testAPinThatCanNotBeKeptIsReportedOnceAndTriedAgain() async throws {
        // A file is where the folder should be.
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: folder)
        try await run { board in
            var failures = 0
            board.onFailure = { _ in failures += 1 }
            board.add(pin())
            board.add(pin())
            await board.waitUntilIdle()
            XCTAssertEqual(failures, 1)

            try FileManager.default.removeItem(at: folder)
            board.pins[0].move(to: display.origin)
            await board.waitUntilIdle()
            XCTAssertEqual(files(), files(of: board.pins.map(\.id)))
        }
    }

    // MARK: - What is wrong with it

    func testDamagedFilesCostOnlyTheirOwnPin() async throws {
        var ids: [UUID] = []
        try await run { board in
            for _ in 0..<5 { board.add(pin()) }
            ids = board.pins.map(\.id)
        }
        // No picture, half a picture, a picture that isn't one, an unreadable
        // record, and no record.
        try FileManager.default.removeItem(at: url(ids[0], "png"))
        try Data(contentsOf: url(ids[1], "png")).dropLast(200).write(to: url(ids[1], "png"))
        try Data("?".utf8).write(to: url(ids[2], "json"))
        try FileManager.default.removeItem(at: url(ids[3], "json"))
        try Data("?".utf8).write(to: folder.appendingPathComponent(ids[0].uuidString + ".json.sb-half-written"))

        try await run { board in
            XCTAssertEqual(Set(board.pins.map(\.id)), [ids[2], ids[4]])
            XCTAssertTrue(try board.pins.allSatisfy { try self.frame(of: $0).intersects(display) })
            await board.waitUntilIdle()
            XCTAssertEqual(files(), files(of: [ids[2], ids[4]]), "the rest is cleared away")
        }
        try Data("?".utf8).write(to: url(ids[4], "png"))
        try await run { board in XCTAssertEqual(board.pins.map(\.id), [ids[2]]) }
    }

    func testAPinFromADisplayThatIsGoneComesToOneThatIsThere() async throws {
        let other = display.offsetBy(dx: 5000, dy: 300)
        var frame = NSRect.zero
        PinWindowController.displays = { [PinWindowTests.display, other] }
        try await run { board in
            board.add(pin())
            board.pins[0].move(to: NSPoint(x: other.midX, y: other.midY))
            frame = try self.frame(of: board.pins[0])
        }
        PinWindowController.displays = { [PinWindowTests.display] }
        try await run { board in XCTAssertTrue(display.contains(try self.frame(of: board.pins[0]))) }
        PinWindowController.displays = { [PinWindowTests.display, other] }
        try await run { board in XCTAssertEqual(try self.frame(of: board.pins[0]), frame, "it goes back with it") }
    }

    func testImpossibleValuesAreNotUsed() async throws {
        var id = UUID(), good: PinRecord?
        try await run { board in
            board.add(pin())
            (id, good) = (board.pins[0].id, board.pins[0].record)
        }
        let changes: [(inout PinRecord) -> Void] = [
            { $0.x = 1e15 }, { $0.y = -1e15 }, { $0.scale = 0 }, { $0.scale = -2 }, { $0.scale = 1e9 }, { $0.scale = 1e-9 },
            { $0.opacity = 0 }, { $0.opacity = 7 }, { $0.width = 1e9 }, { $0.height = 0 }, { $0.width = 20 },
        ]
        for (index, change) in changes.enumerated() {
            var record = try XCTUnwrap(good)
            change(&record)
            try JSONEncoder().encode(record).write(to: url(id, "json"))
            try await run { board in
                let pin = try XCTUnwrap(board.pins.first), part = try self.frame(of: pin).intersection(display)
                XCTAssertGreaterThanOrEqual(min(part.width, part.height), 19, "\(index)")
                XCTAssertEqual(pin.image.size, NSSize(width: 300, height: 200), "\(index)")
                XCTAssertEqual(pin.options.opacity, 1, "\(index)")
                XCTAssertTrue(pin.geometry.scales.contains(pin.geometry.scale), "\(index)")
            }
        }
    }

    /// Files of an older or a newer macshot.
    func testARecordIsReadWhateverIsMissing() throws {
        let record = PinRecord(createdAt: Date(timeIntervalSinceReferenceDate: 5.25), width: 1, height: 2, x: 3, y: 4, scale: 0.7,
                               opacity: 0.4, isLocked: true, isHiddenFromCaptures: true, isHidden: true)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        func read(_ json: [String: Any]) throws -> PinRecord {
            try JSONDecoder().decode(PinRecord.self, from: JSONSerialization.data(withJSONObject: json))
        }
        XCTAssertEqual(try read(json), record)
        XCTAssertEqual(try read([:]), PinRecord())

        let values = Reflect.describedProperties(of: record), defaults = Reflect.describedProperties(of: PinRecord())
        for name in Reflect.propertyNames(of: record) {
            XCTAssertNotEqual(values[name], defaults[name], "\(name) needs a value of its own in this test")
            for broken in [nil, "?"] as [Any?] {
                var changed = json, expected = values
                changed[name] = broken
                expected[name] = defaults[name]
                XCTAssertEqual(Reflect.describedProperties(of: try read(changed)), expected, name)
            }
        }
    }
}

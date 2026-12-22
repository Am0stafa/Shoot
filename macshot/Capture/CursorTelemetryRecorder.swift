import AppKit
import CoreGraphics
import CoreMedia
import ImageIO
import UniformTypeIdentifiers

/// Appends telemetry records to disk. All calls must happen on one serial
/// queue (the recorder's). Data reaches the file in small batches so an
/// interrupted recording keeps nearly everything that was sampled.
nonisolated final class CursorTelemetryWriter {
    private let handle: FileHandle
    private var buffer = Data()
    private var lastSync = CFAbsoluteTimeGetCurrent()
    private(set) var isClosed = false
    /// Bytes written so far, including the header.
    private(set) var byteCount = 0

    init(url: URL, header: CursorTelemetry.Header) throws {
        let headerData = try CursorTelemetry.encodeHeader(header)
        guard FileManager.default.createFile(atPath: url.path, contents: headerData,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        byteCount = headerData.count
    }

    func append(_ event: CursorTelemetry.Event) {
        guard !isClosed else { return }
        CursorTelemetry.encode(event, into: &buffer)
        // Keep memory bounded even if flushing were delayed.
        if buffer.count >= 64 * 1024 { flush() }
    }

    /// Hands buffered records to the kernel; every ten seconds also forces
    /// them to stable storage, matching the MP4 fragment interval.
    func flush(forceSync: Bool = false) {
        guard !isClosed else { return }
        if !buffer.isEmpty {
            do {
                try handle.write(contentsOf: buffer)
                byteCount += buffer.count
            } catch {
                // Telemetry is an enhancement: a full disk stops it, never the take.
                close()
                return
            }
            buffer.removeAll(keepingCapacity: true)
        }
        let now = CFAbsoluteTimeGetCurrent()
        if forceSync || now - lastSync >= 10 {
            try? handle.synchronize()
            lastSync = now
        }
    }

    func close() {
        guard !isClosed else { return }
        if !buffer.isEmpty { try? handle.write(contentsOf: buffer); byteCount += buffer.count }
        buffer.removeAll()
        try? handle.synchronize()
        try? handle.close()
        isClosed = true
    }

    deinit { close() }
}

/// Decides which records a pointer poll produces. Stationary polls write
/// nothing; the first change after a pause is preceded by a "hold" sample
/// at the resting position, so playback never drifts across a pause.
///
/// Button states alone miss a click whose press and release both fall
/// between two polls, which is how a trackpad's tap to click arrives. The
/// window server's running count of presses still counts it, so a count
/// that advanced further than the states explain becomes the clicks the
/// polls missed.
nonisolated struct PointerSampler {
    static let sampleInterval: Double = 0.008
    static let holdThreshold: Double = 0.02
    /// How long a recovered tap holds its button: about one video frame.
    static let tapDuration: Double = 1.0 / 60
    /// A count advancing further than this between two polls is no burst of
    /// clicks (the counter was reset or misread): it only moves the baseline.
    static let maxPressesPerPoll = 8
    /// A hold sample lands at least this long before a recovered click.
    private static let holdLead: Double = 0.001

    private var lastX: Float = .nan
    private var lastY: Float = .nan
    private var lastWritten: Double = -.infinity
    private var lastSampleTime: Double?
    private var buttonsDown: [Bool] = [false, false, false]
    /// Press counts at the previous poll, per button.
    private var pressCounts: [UInt32?] = [nil, nil, nil]
    /// Presses the button state showed before the press count included them.
    private var uncountedPresses: [Int] = [0, 0, 0]
    /// Pressed on a hidden area, until the next press.
    private var isPressHidden: [Bool] = [false, false, false]

    /// - Parameters:
    ///   - isHidden: The pointer is on something the take doesn't show, so a press
    ///     is none to whoever watches it. A drag that starts elsewhere stays one.
    ///   - buttons: Left, right and other button states.
    ///   - pressCounts: The window server's running press count for each
    ///     button, read before `buttons`, or fewer (or none) where there is
    ///     no count to compare.
    ///   - pressAge: Seconds since a button's latest press. Called only when
    ///     the polls missed one of its presses; an age outside the time
    ///     since the previous poll (or NaN) spreads the changes evenly.
    mutating func sample(time now: Double, x: Float, y: Float, isHidden: Bool = false, buttons: [Bool],
                         pressCounts counts: [UInt32] = [],
                         pressAge: (Int) -> Double = { _ in 0 }) -> [CursorTelemetry.Event] {
        let kinds: [CursorTelemetry.Button] = [.left, .right, .other]
        var changes: [(time: Double, button: CursorTelemetry.Button, down: Bool)] = []
        for (index, down) in buttons.prefix(3).enumerated() {
            let wasDown = buttonsDown[index]
            buttonsDown[index] = down
            let presses = pressesSinceLastPoll(index, pressed: down && !wasDown,
                                               count: index < counts.count ? counts[index] : nil)
            let transitions = Self.transitions(wasDown: wasDown, isDown: down, presses: presses)
            // An ordinary press or release is stamped when the poll saw it.
            let times = transitions.count > 1
                ? Self.times(for: transitions, after: lastSampleTime ?? now, until: now, latestPress: now - pressAge(index))
                : [now]
            for (isDown, time) in zip(transitions, times) {
                if isDown { isPressHidden[index] = isHidden }
                if !isPressHidden[index] { changes.append((time, kinds[index], isDown)) }
            }
        }
        // Several buttons' recovered clicks interleave in time. Ties keep
        // their order, so a tap's release never precedes its press.
        if changes.count > 1 {
            changes = changes.enumerated()
                .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
                .map(\.element)
        }
        var events: [CursorTelemetry.Event] = changes.map {
            .button(time: $0.time, button: $0.button, down: $0.down, x: x, y: y)
        }
        if events.isEmpty, x != lastX || y != lastY { events.append(.move(time: now, x: x, y: y)) }
        if !events.isEmpty {
            // After a pause, first record where the pointer rested, ahead of
            // everything this poll found (a recovered click predates it).
            let hold = min(now - Self.sampleInterval, (changes.first?.time ?? now) - Self.holdLead)
            if lastX.isFinite, now - lastWritten > Self.holdThreshold, hold > lastWritten {
                events.insert(.move(time: hold, x: lastX, y: lastY), at: 0)
            }
            lastWritten = now
        }
        lastX = x; lastY = y
        lastSampleTime = now
        return events
    }

    /// Drops the press counts, so presses made while sampling was paused are
    /// never taken for clicks the polls missed.
    mutating func forgetPresses() {
        pressCounts = [nil, nil, nil]
        uncountedPresses = [0, 0, 0]
        lastSampleTime = nil
    }

    /// Presses of one button since the previous poll: the one its state
    /// showed, plus any the window server counted that the state missed.
    private mutating func pressesSinceLastPoll(_ index: Int, pressed: Bool, count: UInt32?) -> Int {
        let seen = pressed ? 1 : 0
        guard let count else { return seen }
        defer { pressCounts[index] = count }
        guard let previous = pressCounts[index] else { return seen }
        // The counter wraps around; so does the difference.
        var counted = Int(count &- previous)
        guard counted <= Self.maxPressesPerPoll else {
            uncountedPresses[index] = 0
            return seen
        }
        // Counts of presses the state already showed at an earlier poll.
        let settled = min(uncountedPresses[index], counted)
        uncountedPresses[index] -= settled
        counted -= settled
        if seen > counted {
            uncountedPresses[index] = min(uncountedPresses[index] + seen - counted, Self.maxPressesPerPoll)
        }
        return max(counted, seen)
    }

    /// A button's changes between two polls (true = pressed), given its
    /// state at each and the presses in between. A held button is released
    /// first, each press goes down and back up, and a button still held ends
    /// on its last press.
    static func transitions(wasDown: Bool, isDown: Bool, presses: Int) -> [Bool] {
        var result: [Bool] = wasDown ? [false] : []
        for _ in 0..<max(0, presses) { result += [true, false] }
        if isDown, result.last == false { result.removeLast() }
        return result
    }

    /// Times for several changes between the polls at `previousPoll` and
    /// `now`. The latest press happened at `latestPress` (the window server
    /// knows); earlier changes are spread evenly before it, and a release
    /// after it follows a tap's length later, never past `now`.
    static func times(for transitions: [Bool], after previousPoll: Double, until now: Double,
                      latestPress: Double) -> [Double] {
        let start = min(previousPoll, now)
        guard let last = transitions.lastIndex(of: true) else { return transitions.map { _ in now } }
        let press = latestPress > start && latestPress <= now
            ? latestPress
            : start + (now - start) * Double(last + 1) / Double(transitions.count + 1)
        return transitions.indices.map { index in
            index < last ? start + (press - start) * Double(index + 1) / Double(last + 1)
                : index == last ? press : min(press + tapDuration * Double(index - last), now)
        }
    }
}

/// Samples the pointer during a recording and streams it to a telemetry file.
///
/// Position, buttons and press counts are polled on a background queue with
/// Core Graphics calls that need no Input Monitoring permission; the counts
/// recover taps too quick for the polls to see. The cursor image is read on
/// the main thread (AppKit) at a lower rate and deduplicated. Keystrokes arrive
/// from the existing keystroke overlay's event tap when that feature is on.
final class CursorTelemetryRecorder {
    private let queue = DispatchQueue(label: "macshot.cursor-telemetry", qos: .userInitiated)
    nonisolated(unsafe) private var writer: CursorTelemetryWriter?
    nonisolated(unsafe) private var sampler = PointerSampler()
    nonisolated(unsafe) private var paused = false
    nonisolated(unsafe) private var hiddenAreas: [CGRect] = []
    nonisolated(unsafe) private var lastFlush = CFAbsoluteTimeGetCurrent()
    private var positionTimer: DispatchSourceTimer?
    private var shapeTimer: Timer?
    private var knownShapes: [Int: UInt32] = [:]
    private var nextShapeID: UInt32 = 1
    private var currentShapeID: UInt32 = 0
    private let findHiddenAreas: () -> [CGRect]
    private var knownHiddenAreas: [CGRect] = []
    /// Global display region (Core Graphics coordinates: top-left origin of
    /// the primary display, points) that the video covers.
    private let regionOrigin: CGPoint
    private let regionSize: CGSize

    let url: URL

    /// - Parameters:
    ///   - region: Recorded area in global Core Graphics coordinates.
    ///   - hiddenAreas: Where the take leaves out what is under the pointer:
    ///     the recording bar, for example. Studio would zoom in on a click
    ///     there. In the same coordinates, and asked for again and again.
    init(url: URL, region: CGRect, header: CursorTelemetry.Header, hiddenAreas: @escaping () -> [CGRect] = { [] }) throws {
        self.url = url
        regionOrigin = region.origin
        regionSize = region.size
        findHiddenAreas = hiddenAreas
        writer = try CursorTelemetryWriter(url: url, header: header)
    }

    /// Global CG rect for an AppKit screen rect (bottom-left origin).
    static func globalRegion(forAppKitRect rect: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? rect.maxY
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Normalized position of a global point inside the recorded region.
    nonisolated static func normalized(_ point: CGPoint, origin: CGPoint, size: CGSize) -> (Float, Float) {
        guard size.width > 0, size.height > 0 else { return (0, 0) }
        return (Float((point.x - origin.x) / size.width), Float((point.y - origin.y) / size.height))
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(2))
        let origin = regionOrigin, size = regionSize
        timer.setEventHandler { [weak self] in self?.samplePointer(origin: origin, size: size) }
        positionTimer = timer
        timer.resume()

        let shapes = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sampleShape()
                self?.followHiddenAreas()
            }
        }
        RunLoop.main.add(shapes, forMode: .common)
        shapeTimer = shapes
        sampleShape()
        followHiddenAreas()
    }

    /// Called on the writer queue with the host time of the first video frame.
    nonisolated func markStart(hostTime: Double) {
        queue.async { [weak self] in self?.writer?.append(.start(time: hostTime)) }
    }

    func pause() {
        let now = Self.hostNow()
        queue.async { [weak self] in
            guard let self, !self.paused else { return }
            self.paused = true
            self.writer?.append(.pause(time: now))
        }
    }

    func resume(pausedDuration: Double) {
        let now = Self.hostNow()
        queue.async { [weak self] in
            guard let self, self.paused else { return }
            self.paused = false
            // Clicks made while paused are not part of the take.
            self.sampler.forgetPresses()
            self.writer?.append(.resume(time: now, pausedDuration: pausedDuration))
            self.writer?.flush()
        }
    }

    /// Keystrokes are recorded only when the user enabled keystroke display.
    nonisolated func recordKey(down: Bool, keyCode: UInt16, modifiers: UInt32, characters: String) {
        let now = Self.hostNow()
        queue.async { [weak self] in
            guard let self, !self.paused else { return }
            self.writer?.append(.key(time: now, down: down, keyCode: keyCode, modifiers: modifiers, characters: characters))
        }
    }

    /// Stops sampling and closes the file. Blocks briefly until the last
    /// batch is written so the editor opening next can read it.
    func stop() {
        positionTimer?.cancel()
        positionTimer = nil
        shapeTimer?.invalidate()
        shapeTimer = nil
        queue.sync { writer?.close(); writer = nil }
    }

    nonisolated static func hostNow() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    // MARK: Sampling

    /// Press counters for the left and right buttons, which catch a trackpad
    /// tap (or a two-finger tap) between two polls. The other-button counter
    /// also counts side buttons, which aren't clicks, so it is left out.
    nonisolated private static let pressEventTypes: [CGEventType] = [.leftMouseDown, .rightMouseDown]

    nonisolated private func samplePointer(origin: CGPoint, size: CGSize) {
        guard let writer, !paused else { return }
        guard let location = CGEvent(source: nil)?.location else { return }
        let now = Self.hostNow()
        let (x, y) = Self.normalized(location, origin: origin, size: size)
        // Counts before states: a press landing between the two reads then
        // shows in the state first, which the sampler matches to the count
        // on a later poll instead of taking it for a second click.
        let presses = Self.pressEventTypes.map { CGEventSource.counterForEventType(.combinedSessionState, eventType: $0) }
        let buttons = [CGMouseButton.left, .right, .center].map {
            CGEventSource.buttonState(.combinedSessionState, button: $0)
        }
        let isHidden = hiddenAreas.contains { $0.contains(location) }
        let events = sampler.sample(time: now, x: x, y: y, isHidden: isHidden, buttons: buttons, pressCounts: presses) { index in
            guard Self.pressEventTypes.indices.contains(index) else { return .nan }
            return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Self.pressEventTypes[index])
        }
        for event in events { writer.append(event) }
        let wall = CFAbsoluteTimeGetCurrent()
        if wall - lastFlush >= 0.5 {
            writer.flush()
            lastFlush = wall
        }
    }

    private func followHiddenAreas() {
        let areas = findHiddenAreas()
        guard areas != knownHiddenAreas else { return }
        knownHiddenAreas = areas
        queue.async { [weak self] in self?.hiddenAreas = areas }
    }

    private func sampleShape() {
        guard let cursor = NSCursor.currentSystem else { return }
        let image = cursor.image
        guard let signature = Self.signature(of: image) else { return }
        let id: UInt32
        if let known = knownShapes[signature] {
            id = known
        } else {
            guard let png = Self.pngData(for: image) else { return }
            id = nextShapeID
            nextShapeID &+= 1
            knownShapes[signature] = id
            let shape = CursorTelemetry.Shape(id: id, hotspot: cursor.hotSpot, size: image.size, png: png)
            queue.async { [weak self] in self?.writer?.append(.shapeDefinition(shape)) }
        }
        guard id != currentShapeID else { return }
        currentShapeID = id
        let now = Self.hostNow()
        queue.async { [weak self] in
            guard let self, !self.paused else { return }
            self.writer?.append(.shape(time: now, id: id))
        }
    }

    /// Cheap identity for a cursor image: its smallest representation's bytes.
    private static func signature(of image: NSImage) -> Int? {
        let reps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        guard let rep = reps.min(by: { $0.pixelsWide < $1.pixelsWide }), let bytes = rep.bitmapData else {
            return image.representations.isEmpty ? nil : Int(bitPattern: UInt(image.size.width * 1000 + image.size.height))
        }
        var hasher = Hasher()
        hasher.combine(rep.pixelsWide)
        hasher.combine(rep.pixelsHigh)
        hasher.combine(bytes: UnsafeRawBufferPointer(start: bytes, count: rep.bytesPerRow * rep.pixelsHigh))
        return hasher.finalize()
    }

    /// PNG of the sharpest representation, capped at 8× the point size.
    private static func pngData(for image: NSImage) -> Data? {
        let reps = image.representations.compactMap { $0 as? NSBitmapImageRep }
            .filter { CGFloat($0.pixelsWide) <= image.size.width * 8 + 1 }
        if let best = reps.max(by: { $0.pixelsWide < $1.pixelsWide }),
           let data = best.representation(using: .png, properties: [:]) {
            return data
        }
        var rect = CGRect(origin: .zero, size: CGSize(width: image.size.width * 4, height: image.size.height * 4))
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .png, properties: [:])
    }
}

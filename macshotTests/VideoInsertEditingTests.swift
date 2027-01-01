import AppKit
import XCTest

/// Changing inserts: trimming, replacing, reordering, typing a title, and
/// bringing in several files at once.
@MainActor
final class VideoInsertEditingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func clip(_ length: Double, start: Double = 0, for seconds: Double? = nil, at time: Double = 1) -> VideoInsertSegment {
        VideoInsertSegment(kind: .clip, atTime: time, duration: seconds ?? length - start, fileName: "insert-1.mov", displayName: "a.mov",
                           mediaStart: start, mediaDuration: length, mediaSize: CGSize(width: 320, height: 180), hasAudio: true)
    }

    private func media(_ kind: VideoMediaInfo.Kind, _ duration: Double = 0) -> VideoEditorWindowController.ImportedMedia {
        .init(fileName: "insert-2.bin", displayName: "b.bin",
              info: VideoMediaInfo(kind: kind, duration: duration, size: CGSize(width: 640, height: 480), videoBitrate: kind == .video ? 5e6 : 0))
    }

    func testTrimmingAClipKeepsTheOtherEnd() {
        let clip = clip(10.017)
        clip.trimHead(to: 2.52)
        XCTAssertEqual(clip.mediaStart, 2.5)
        XCTAssertEqual(clip.duration, 7.517, accuracy: 0.0001, "its end is where it was")
        clip.trimTail(to: 6)
        XCTAssertEqual(clip.mediaStart, 2.5)
        XCTAssertEqual(clip.duration, 3.5, accuracy: 0.0001)
        clip.trimHead(to: 9)
        XCTAssertEqual(clip.duration, VideoInsertSegment.minDuration, accuracy: 0.0001, "never past its end")
        XCTAssertEqual(clip.mediaStart, 5.8, accuracy: 0.0001)
        clip.trimHead(to: -3)
        clip.trimTail(to: 10.01)
        XCTAssertEqual([clip.mediaStart, clip.duration], [0, 10.017], "the last frames aren't lost to rounding")
        clip.trimHead(to: 1.0 / 30, exactly: true)
        clip.trimTail(to: 2 + 1.0 / 30, exactly: true)
        XCTAssertEqual(clip.mediaStart, 1.0 / 30, accuracy: 1e-9, "to the frame at the playhead")
        XCTAssertEqual(clip.duration, 2, accuracy: 1e-9)
        clip.trimTail(to: 99, exactly: true)
        XCTAssertEqual(clip.mediaStart + clip.duration, 10.017, accuracy: 0.0001)
        clip.setLength(.zero)
        XCTAssertEqual(clip.duration, VideoInsertSegment.minDuration)
        let card = VideoInsertSegment(kind: .card, atTime: 0, duration: 3)
        card.setLength(1.234)
        XCTAssertEqual(card.duration, 1.25, accuracy: 0.0001)
        card.setLength(1000)
        XCTAssertEqual(card.duration, VideoInsertSegment.maxStillDuration)
    }

    func testReplacingAFileKeepsTheRest() {
        let whole = clip(4)
        whole.fit = .fill
        whole.volume = 0.5
        whole.transition = 1
        let id = whole.id
        whole.replaceMedia(with: media(.video, 9))
        XCTAssertEqual([whole.mediaStart, whole.duration, whole.mediaDuration], [0, 9, 9], "one played whole is played whole again")
        XCTAssertEqual([whole.volume, whole.transition, whole.atTime], [0.5, 1, 1])
        XCTAssertEqual(whole.fit, .fill)
        XCTAssertEqual(whole.id, id)
        XCTAssertEqual([whole.fileName, whole.displayName], ["insert-2.bin", "b.bin"])
        XCTAssertEqual(whole.mediaSize, CGSize(width: 640, height: 480))
        XCTAssertFalse(whole.hasAudio)
        XCTAssertEqual(whole.mediaBitrate, 5e6)

        let part = clip(10, start: 2, for: 3)
        part.replaceMedia(with: media(.video, 9))
        XCTAssertEqual([part.mediaStart, part.duration], [0, 3], "a part stays as long as it was")
        part.replaceMedia(with: media(.video, 1.5))
        XCTAssertEqual(part.duration, 1.5, "but no longer than the file")
        part.replaceMedia(with: media(.image))
        XCTAssertEqual(part.kind, .picture)
        XCTAssertEqual(part.duration, VideoInsertSegment.defaultStillDuration)
        part.setLength(7)
        part.replaceMedia(with: media(.image))
        XCTAssertEqual(part.duration, 7, "a picture for a picture")
        part.replaceMedia(with: media(.video, 12))
        XCTAssertEqual(part.kind, .clip)
        XCTAssertEqual(part.duration, 12)
    }

    func testMovingToTheStartOrEndPlaysFirstOrLastOfAll() {
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        project.trimStart = 1
        project.trimEnd = 9
        let (a, b, c) = (clip(1, at: 1), clip(1, at: 5), clip(1, at: 9))
        project.inserts = [c, a, b]
        VideoInsertPlan.move(b.id, toStart: true, in: project)
        XCTAssertEqual(b.atTime, 1)
        func order() -> [UUID] { VideoRenderPlanner.pieces(project: project, from: 1, to: 9).compactMap(\.insertID) }
        XCTAssertEqual(order(), [b.id, a.id, c.id], "before an intro that is there already")
        VideoInsertPlan.move(b.id, toStart: false, in: project)
        XCTAssertEqual(order(), [a.id, c.id, b.id])
        XCTAssertEqual(project.inserts.count, 3)
        // Those at one moment can change places.
        XCTAssertEqual(VideoInsertPlan.neighbour(of: b.id, earlier: true, in: project), project.inserts.firstIndex { $0.id == c.id })
        XCTAssertNil(VideoInsertPlan.neighbour(of: b.id, earlier: false, in: project))
        XCTAssertNil(VideoInsertPlan.neighbour(of: a.id, earlier: true, in: project))
        XCTAssertNil(VideoInsertPlan.neighbour(of: a.id, earlier: false, in: project), "the others are at another moment")
        XCTAssertNil(VideoInsertPlan.neighbour(of: UUID(), earlier: true, in: project))
    }

    func testThePictureToShowIsAWholeOne() {
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        let (first, second, outro) = (clip(4, at: 5), clip(4, at: 5), clip(4, at: 10))
        for insert in [first, second, outro] { insert.transition = 0.5 }
        project.inserts = [first, second, outro]
        XCTAssertEqual(VideoInsertPlan.firstWholePicture(of: first), 0.5)
        XCTAssertEqual(VideoInsertPlan.lastWholePicture(of: first, in: project), 4, "the next one dissolves in over it")
        XCTAssertEqual(VideoInsertPlan.lastWholePicture(of: second, in: project), 3.5)
        XCTAssertEqual(VideoInsertPlan.lastWholePicture(of: outro, in: project), 4)
        first.duration = 0.4
        XCTAssertEqual(VideoInsertPlan.firstWholePicture(of: first), 0.2, "halfway, where a short one is whole")
    }

    /// A title is in the picture with every key, and typing it is one step to undo.
    func testTypingShowsAtOnceAndIsOneStep() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let card = VideoInsertSegment(kind: .card, atTime: 0.5, duration: 1)
        document.edit([.segments, .timing, .render]) { $0.inserts = [card] }
        let typing = LiveTyping(document) { text in document.edit([.render, .segments]) { $0.inserts[0].card.title = text } }
        let field = NSTextField(string: "")
        for text in ["H", "He", "Hey"] {
            field.stringValue = text
            typing.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            XCTAssertEqual(document.project.inserts[0].card.title, text)
            XCTAssertTrue(document.isInGesture)
        }
        typing.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        XCTAssertFalse(document.isInGesture)
        document.undo()
        XCTAssertEqual(document.project.inserts[0].card.title, "")
        XCTAssertTrue(document.canUndo, "adding the card is a step of its own")
        // A pause ends the step too, also when the field is gone by then.
        field.stringValue = "Later"
        typing.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        for _ in 0..<250 where document.isInGesture { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(document.isInGesture)
    }

    /// Undo while the title is still being typed in takes the typing back
    /// for good: in the panel's field too, or leaving it would type it again.
    func testUndoReachesTheFieldBeingTypedIn() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let card = InsertFixture.card(.gray, title: "Title", at: 0.5, for: 1)
        document.edit([.segments, .timing, .render]) { $0.inserts = [card] }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 500), styleMask: .titled, backing: .buffered, defer: true)
        let panel = VideoInspectorView(document: document)
        defer { panel.tearDown() }
        panel.frame = window.contentLayoutRect
        window.contentView?.addSubview(panel)
        document.select(.insert(card.id))
        panel.editCardTitle()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(editor.string, "Title")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 5), "the next thing typed replaces it")
        editor.insertText("Welcome", replacementRange: editor.selectedRange())
        XCTAssertEqual(document.project.inserts[0].card.title, "Welcome")

        panel.endTyping()
        XCTAssertFalse(document.isInGesture, "an open step can't be undone")
        document.undo()
        XCTAssertEqual(document.project.inserts[0].card.title, "Title")
        panel.editCardTitle()
        XCTAssertEqual((window.firstResponder as? NSTextView)?.string, "Title")
        panel.endTyping()
        XCTAssertFalse(window.firstResponder is NSTextView)
        XCTAssertEqual(document.project.inserts[0].card.title, "Title")
        document.redo()
        XCTAssertEqual(document.project.inserts[0].card.title, "Welcome", "leaving the field isn't an edit")
    }

    // MARK: Files

    func testDroppedFilesAreSortedByWhatTheyCanBecome() {
        func files(_ names: String...) -> VideoDroppedFiles { VideoDroppedFiles(names.map { directory.appendingPathComponent($0) }) }
        let mixed = files("b 10.MOV", "b 9.mp4", "song.wav", "a.png", "voice.m4a", "page.html", "no extension", "shot.avif")
        XCTAssertEqual(mixed.media.map(\.lastPathComponent), ["a.png", "b 9.mp4", "b 10.MOV", "shot.avif"])
        XCTAssertEqual(mixed.sounds.map(\.lastPathComponent), ["song.wav", "voice.m4a"])
        XCTAssertTrue(files("page.html").isEmpty)
        XCTAssertFalse(files("song.wav").isEmpty)
    }

    /// One import runs at a time, and what waits for it runs in order: also a
    /// step that belongs to the one running, which goes before the rest.
    func testImportsWaitForEachOther() async throws {
        let queue = VideoImportQueue()
        var log: [String] = []
        func start(_ name: String) { XCTAssertFalse(queue.isBusy, name); queue.isBusy = true; log.append(name) }
        /// What an import does when its file is in: free the queue, then use the file.
        func end(_ name: String) { queue.isBusy = false; log.append(name + " used") }
        queue.add {
            start("one")
            queue.add(first: true) { log.append("after one") }
        }
        queue.add { start("two") }
        queue.add { log.append("done") }
        XCTAssertEqual(log, [], "never at once")
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(log, ["one"])
        end("one")
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(log, ["one", "one used", "after one", "two"])
        end("two")
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(log, ["one", "one used", "after one", "two", "two used", "done"])
    }

    // MARK: Reopening

    func testAReopenedProjectPlaysTheSameInserts() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let clip = try await InsertFixture.clip(.init(mark: .blue, frames: 30, tone: 5000), in: document, at: 1, for: 0.6, from: 0.2)
        clip.fit = .fill
        clip.volume = 0.5
        clip.transition = 0.25
        let picture = try InsertFixture.still(.magenta, in: document, at: 0, for: 0.5, number: 77)
        let card = InsertFixture.card(.gray, title: "The end", at: 2, for: 1)
        card.card.subtitle = "Really"
        card.card.textColor = VideoRGBA(1, 0.5, 0)
        document.edit([.segments, .timing, .render]) { $0.inserts = [clip, picture, card] }
        let length = VideoRenderPlanner.outputDuration(project: document.project)
        XCTAssertEqual(length, 2 + 0.6 + 0.5 + 1, accuracy: 0.001)
        document.saveNow(synchronously: true)

        let again = try await InsertFixture.open(document.source.originalURL, in: directory)
        defer { again.saveNow(synchronously: true) }
        XCTAssertEqual(again.project.inserts.map(\.id), [clip.id, picture.id, card.id])
        func encoded(_ insert: VideoInsertSegment) throws -> Data { let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys; return try encoder.encode(insert) }
        for (before, after) in zip([clip, picture, card], again.project.inserts) { XCTAssertEqual(try encoded(before), try encoded(after)) }
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: again.project), length, accuracy: 0.0001)
        let shots = try InsertFixture.shots(try await InsertFixture.export(again, "medium", to: directory))
        XCTAssertEqual(shots.count, 123)
        XCTAssertEqual([shots[0].mark(), shots[14].mark()], [.magenta, .magenta])
        XCTAssertEqual(shots[7].number(), 77)
        XCTAssertEqual(shots[54].mark(), .blue)
        XCTAssertEqual(shots[54].number(), 15, "nine frames in, from the sixth of its file on")
        XCTAssertEqual(shots[121].mark(), .gray)
    }
}

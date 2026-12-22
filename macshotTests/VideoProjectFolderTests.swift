import AppKit
import XCTest

/// Studio copies what is added to a video into the project's folder. Which of
/// those copies may be deleted once nobody can bring them back.
@MainActor
final class VideoProjectFolderTests: XCTestCase {
    private let overlay = VideoOverlaySegment(kind: .video, fileName: "overlay-0A1B2C3D.mov", displayName: "a.mov", startTime: 0, duration: 1, mediaDuration: 1,
                                              mediaSize: CGSize(width: 16, height: 9), rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))

    /// Two movies of one take, each with an edit of its own.
    private func projects() -> [Data] {
        let first = VideoProject(sourceDuration: 5, look: VideoLook()), second = VideoProject(sourceDuration: 5, look: VideoLook())
        first.overlays = [overlay]
        // It isn't shown, but choosing Picture again brings it back.
        first.look.frame.background.imageName = "background-66666666.png"
        second.inserts = [VideoInsertSegment(kind: .clip, atTime: 1, duration: 1, fileName: "insert-22222222.mp4")]
        second.audioClips = [VideoAudioClip(kind: .music, fileName: "sound-44444444.m4a", displayName: "a", startTime: 0, duration: 1, mediaDuration: 1)]
        second.look.frame.background.kind = .image
        second.look.frame.background.imageName = "look-88888888.png"
        return [first.encoded(), second.encoded()]
    }

    private let used = ["overlay-0A1B2C3D.mov", "background-66666666.png", "insert-22222222.mp4", "sound-44444444.m4a", "look-88888888.png"]
    private let left = ["overlay-11111111.mov", "background-77777777.heic", "insert-33333333.mp4", "sound-55555555.wav", "look-99999999.png"]
    /// None of these is a copy that Studio can make again, or made at all.
    private let others = ["voiceover-AAAAAAAA.caf", "voiceover-AAAAAAAA.json", "Take.mp4", "Take.project.json", "Take merged.project.json", "camera.mov",
                          "cursor.mstl", "session.plist", "overlay-intro.mov", "overlay-1234567.mov", "overlay-123456789.mov", "my overlay-12345678.mov",
                          "Overlay-12345678.mov", "overlay-1234abcd.mov", "overlay-12345678", "overlay-12345678.mov.download", "clip-12345678.mov"]

    func testOnlyCopiesNoEditUsesAreUnused() {
        XCTAssertEqual(VideoProjectFolder.unusedCopies(among: (used + left + others).shuffled(), projects: projects()).sorted(), left.sorted())
        XCTAssertEqual(Set(VideoProjectFolder.unusedCopies(among: used, projects: [projects()[0]])), Set(used.dropFirst(2)))
        // A recording can be called anything.
        XCTAssertEqual(VideoProjectFolder.unusedCopies(among: left + ["overlay-11111111.project.json"], projects: projects()), Array(left.dropFirst()))
    }

    func testNothingIsUnusedUnlessEveryEditCanBeRead() {
        let names = used + left
        XCTAssertEqual(VideoProjectFolder.unusedCopies(among: names, projects: []), [], "nothing was saved")
        XCTAssertEqual(VideoProjectFolder.unusedCopies(among: names, projects: projects() + [nil]), [])
        XCTAssertEqual(VideoProjectFolder.unusedCopies(among: names, projects: projects() + [Data("{".utf8)]), [])
        XCTAssertEqual(VideoProjectFolder.unusedCopies(among: names, projects: projects() + [projects()[0].dropLast(20)]), [])
        for name in ["Take.project.json", "Take merged.project.json", "Take.project copy.json", "TAKE.PROJECT.JSON"] { XCTAssertTrue(VideoProjectFolder.isProject(name), name) }
        for name in ["voiceover-AAAAAAAA.json", "Take.json", "cursor.mstl", "a.project.mov"] { XCTAssertFalse(VideoProjectFolder.isProject(name), name) }
    }

    /// The video in an editor, with nothing done to it.
    private func open(_ video: URL, in directory: URL) async throws -> VideoEditorDocument {
        let snapshot = try VideoSourceSnapshot.prepare(url: video, deleteOnClose: false, workspaceRoot: directory.appendingPathComponent("working"),
                                                       cleanupQueue: DispatchQueue(label: "macshot.tests.project-folder"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        return VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset), externalProjectsRoot: directory.appendingPathComponent("projects"))
    }

    /// A deleted clip, possibly gigabytes, stayed in the project's folder for good.
    func testACopyGoesWithTheLastEditThatUsedIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try await InsertFixture.document(in: directory, frames: 30), folder = try XCTUnwrap(first.projectDirectory)
        let kept = try InsertFixture.still(.red, in: first, at: 0.2, for: 0.5), deleted = try InsertFixture.still(.blue, in: first, at: 0.6, for: 0.5)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("overlay-12345678.app"), withIntermediateDirectories: true)
        func files() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) }
        first.edit([.segments, .timing, .render]) { $0.inserts = [kept, deleted] }
        XCTAssertTrue(first.saveNow(synchronously: true))
        first.edit([.segments, .timing, .render]) { $0.inserts = [kept] }
        let before = try files()
        // Until it is saved, the edit on disk still has it.
        VideoEditorWindowController.removeUnusedImports(of: first)
        XCTAssertEqual(try files(), before)
        XCTAssertTrue(first.saveNow(synchronously: true))

        // An export may still read it.
        var isExporting = true
        let ended = expectation(description: "ended")
        MediaExportCoordinator.shared.start(title: "", status: "", operation: { _, _ in while isExporting { try await Task.sleep(nanoseconds: 1_000_000) } },
                                            completion: { _ in ended.fulfill() })
        VideoEditorWindowController.removeUnusedImports(of: first)
        XCTAssertEqual(try files(), before)
        isExporting = false
        await fulfillment(of: [ended], timeout: 30)
        await MediaExportCoordinator.shared.waitUntilIdle()

        // To look at a video deletes nothing.
        let next = try await open(first.source.originalURL, in: directory)
        XCTAssertEqual(next.project.inserts.map(\.fileName), [kept.fileName])
        XCTAssertTrue(next.saveNow(synchronously: true))
        VideoEditorWindowController.removeUnusedImports(of: next)
        XCTAssertEqual(try files(), before)

        next.edit([.render]) { $0.fadeIn = 0.5 }
        XCTAssertTrue(next.saveNow(synchronously: true))
        VideoEditorWindowController.removeUnusedImports(of: next)
        XCTAssertEqual(try files(), before.subtracting([deleted.fileName]))
        XCTAssertTrue(try files().contains(kept.fileName))
    }

    /// An edit undone while it was being saved was the one on disk all the same.
    func testTheEditOnDiskIsTheLastOne() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await InsertFixture.document(in: directory, frames: 30)
        let folder = try XCTUnwrap(document.projectDirectory), name = document.source.originalURL.deletingPathExtension().lastPathComponent + ".project.json"
        for fade in [0.3, 0.4] {
            document.edit([.render]) { $0.fadeIn = fade }
            document.saveNow()
            document.undo()
            XCTAssertTrue(document.saveNow(synchronously: true))
            // What was being saved is done by now, and changes nothing about that.
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), document.project.encoded())
            document.edit([.render]) { $0.fadeIn = fade }
            XCTAssertTrue(document.saveNow(synchronously: true))
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), document.project.encoded())
        }
    }

    /// An edit that couldn't be read, or was for a video of another length, was
    /// replaced by the first change to the new one.
    func testAnEditThatCantBeUsedIsKept() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try await InsertFixture.document(in: directory, frames: 30), video = first.source.originalURL
        XCTAssertFalse(first.hasUnusedProject)
        first.edit([.render]) { $0.fadeIn = 0.5 }
        XCTAssertTrue(first.saveNow(synchronously: true))
        let folder = try XCTUnwrap(first.projectDirectory), name = video.deletingPathExtension().lastPathComponent + ".project"
        func contents(_ ending: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(name + ending)) }
        let whole = try XCTUnwrap(contents(".json"))
        let used = try await open(video, in: directory)
        XCTAssertFalse(used.hasUnusedProject)
        XCTAssertEqual(used.project.fadeIn, 0.5)

        let other = VideoProject(sourceDuration: 7, look: VideoLook())
        other.overlays = [overlay]
        for (edit, aside) in [(Data(whole.dropLast(9)), ".old.json"), (Data(), ".old 2.json"), (other.encoded(), ".old 3.json")] {
            try edit.write(to: folder.appendingPathComponent(name + ".json"))
            let document = try await open(video, in: directory)
            XCTAssertTrue(document.hasUnusedProject, aside)
            XCTAssertTrue(document.saveNow(synchronously: true))
            XCTAssertEqual(contents(".json"), edit, "\(aside): nothing was changed")
            XCTAssertNil(contents(aside))

            for fade in [0.2, 0.3] {
                document.edit([.render]) { $0.fadeOut = fade }
                XCTAssertTrue(document.saveNow(synchronously: true))
                XCTAssertEqual(contents(aside), edit, aside)
                XCTAssertEqual(contents(".json").flatMap(VideoProject.decode)?.fadeOut, fade, aside)
            }
            let next = try await open(video, in: directory)
            XCTAssertFalse(next.hasUnusedProject)
            XCTAssertEqual(next.project.fadeOut, 0.3)
        }
        // What such an edit uses is still in use.
        XCTAssertTrue(VideoProjectFolder.isProject(name + ".old 3.json"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 4)
    }
}

import Cocoa
import XCTest

/// Files that were dragged out, shared or copied lie in the temporary folder,
/// and nothing says when the other app is done with them. The cleanup goes by
/// age, so what is still needed has to be out of its reach.
@MainActor
final class ScratchCleanupTests: XCTestCase {

    private var temporaryFolder: URL!

    override func setUpWithError() throws {
        temporaryFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("macshot-scratch-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryFolder)
    }

    private var shares: String { TmpScratchDirectory.name + "/" + UUID().uuidString }

    /// A folder with a file in it, both last changed `hours` ago.
    private func file(in folder: String, hours: Double) throws -> URL {
        let folder = temporaryFolder.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("take.mp4")
        try Data("movie".utf8).write(to: file)
        try age(file, hours: hours)
        return file
    }

    private func age(_ file: URL, hours: Double) throws {
        for url in [file, file.deletingLastPathComponent()] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -hours * 3600)],
                                                  ofItemAtPath: url.path)
        }
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func sweep() { _ = ScratchDirectoryCleaner(temporaryFolder: temporaryFolder).sweep() }

    /// It used to take whatever was older than five minutes, among it the
    /// attachment of an open Mail draft and the video on the clipboard.
    func testASharedFileStaysForADay() throws {
        let today = try file(in: shares, hours: 23), yesterday = try file(in: shares, hours: 25)
        sweep()
        XCTAssertTrue(exists(today))
        XCTAssertFalse(exists(yesterday.deletingLastPathComponent()))
    }

    func testAudioOfInterruptedCaptionsGoesAndEverythingElseStays() throws {
        let captions = VideoCaptionTranscriber.folderPrefix
        let left = try file(in: captions + UUID().uuidString, hours: 25)
        let running = try file(in: captions + UUID().uuidString, hours: 1)
        let others = try [file(in: "macshot-editor-sources/" + UUID().uuidString, hours: 100),
                          file(in: "Recording 2026-12-22", hours: 100), file(in: UUID().uuidString, hours: 100)]
        sweep()
        XCTAssertFalse(exists(left.deletingLastPathComponent()))
        XCTAssertTrue(exists(running))
        XCTAssertEqual(others.filter(exists), others)
    }

    func testAHeldFileStaysHoweverOldItIsAndADayAfterwards() throws {
        let file = try file(in: shares, hours: 100)
        var holds = [ScratchHold(file), ScratchHold(file)]
        sweep()
        XCTAssertTrue(exists(file))

        holds.removeLast()
        sweep()
        XCTAssertTrue(exists(file), "it is needed until the last hold is gone")

        holds.removeAll()
        sweep()
        XCTAssertTrue(exists(file), "what was needed until now may still be read")

        try age(file, hours: 25)
        sweep()
        XCTAssertFalse(exists(file))
    }

    /// A hold can end while the sweep is running: between the listing of the
    /// folders and the look at this one.
    func testADayThatStartsDuringTheSweepCounts() throws {
        let folder = try file(in: shares, hours: 100).deletingLastPathComponent()
        DirectorySweeper.sweepDirectories(in: folder.deletingLastPathComponent(), olderThan: 24 * 3600) { _ in
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
            return true
        }
        XCTAssertTrue(exists(folder))
    }

    /// The click sounds of an editor lie in the temporary folder by themselves,
    /// and an editor can stay open for days.
    func testTheSoundsOfAnOpenEditorStay() throws {
        var sounds: SoundEffectsFile? = try SoundEffectsFile([SoundEffectEvent(frame: 100, effect: .press, version: 0)],
                                                             frames: 4_800, in: temporaryFolder)
        let file = try XCTUnwrap(sounds?.url)
        let crashed = temporaryFolder.appendingPathComponent("macshot_effects_\(UUID().uuidString).caf")
        try Data("sound".utf8).write(to: crashed)
        for url in [file, crashed] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100 * 3600)], ofItemAtPath: url.path)
        }
        _ = TmpFileCleaner(temporaryFolder: temporaryFolder).sweep()
        XCTAssertTrue(exists(file))
        XCTAssertFalse(exists(crashed))
        sounds = nil
        XCTAssertFalse(exists(file), "they go with the editor")
    }

    /// A finished take is held on its way to the clipboard too, and it is not
    /// scratch: its folder is the user's.
    func testAHoldChangesNothingOutsideTheTemporaryFolder() throws {
        let folder = URL(fileURLWithPath: "/private/tmp/macshot-hold-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let before = Date(timeIntervalSinceNow: -7200)
        try FileManager.default.setAttributes([.modificationDate: before], ofItemAtPath: folder.path)
        _ = ScratchHold(folder.appendingPathComponent("take.mp4"))
        let after = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date)
        XCTAssertEqual(after.timeIntervalSince(before), 0, accuracy: 1)
    }

    func testACopiedVideoStaysUntilSomethingElseIsCopied() throws {
        let name = NSPasteboard.Name("macshot.tests.\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: name)
        defer { pasteboard.releaseGlobally() }
        let file = try file(in: shares, hours: 0)
        VideoExportClipboard.copy(file, to: pasteboard)

        try age(file, hours: 100)
        ClipboardFile.releaseIfReplaced()
        sweep()
        XCTAssertTrue(exists(file), "copied before the weekend, pasted after it")

        pasteboard.clearContents()
        pasteboard.setString("something else", forType: .string)
        ClipboardFile.releaseIfReplaced()
        try age(file, hours: 25)
        sweep()
        XCTAssertFalse(exists(file))
    }
}

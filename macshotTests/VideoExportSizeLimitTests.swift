import AVFoundation
import XCTest

/// "Fit under": the file that is published is under the limit, or the export
/// fails and says so.
@MainActor
final class VideoExportSizeLimitTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func size(_ url: URL) throws -> Int64 {
        Int64(try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int))
    }

    /// Makes a movie larger without changing what plays: a box readers skip.
    nonisolated private static func pad(_ url: URL, by bytes: Int) throws {
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        var box = Data(count: bytes)
        for (index, byte) in [UInt8](withUnsafeBytes(of: UInt32(bytes).bigEndian, Array.init) + Array("free".utf8)).enumerated() {
            box[index] = byte
        }
        try file.write(contentsOf: box)
    }

    private final class Tries: @unchecked Sendable {
        private let lock = NSLock()
        nonisolated(unsafe) private var sizes: [Int64] = []
        nonisolated func add(_ size: Int64) -> Int { lock.withLock { sizes.append(size); return sizes.count } }
        nonisolated var all: [Int64] { lock.withLock { sizes } }
    }

    /// Saves like the editor does: into a staging file that replaces the
    /// destination once it is complete.
    private func save(_ job: VideoExportJob, to destination: URL, onRetry: @MainActor (Int?) -> Void = { _ in }) async throws {
        let save = try AtomicMediaSave(destinationURL: destination)
        try await job.export(to: save.stagingURL, onRetry: onRetry)
        try await MediaExportIO.perform { try save.commit() }
    }

    // MARK: The second try

    /// Both tries write to one path. The second must be judged, and
    /// published, by its own size and not by the first one's.
    func testTheSecondTryIsMeasuredByItsOwnFile() async throws {
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory, tones: [440]), in: directory)
        var settings = VideoExportSettings()
        settings.sizeLimit = 1
        let destination = directory.appendingPathComponent("small.mp4")
        try Data("an earlier export".utf8).write(to: destination)
        let job = try VideoEditorExporter(document: document).mp4Job(settings, outputURL: destination)
        let tries = Tries()
        job.write = { request, progress in
            try await VideoTranscoder.export(request, progress: progress)
            func size() throws -> Int64 {
                Int64(try FileManager.default.attributesOfItem(atPath: request.outputURL.path)[.size] as? Int ?? 0)
            }
            if tries.all.isEmpty { try Self.pad(request.outputURL, by: 1_200_000) }
            _ = tries.add(try size())
        }
        var retries: [Int?] = []
        try await save(job, to: destination) { retries.append($0) }
        XCTAssertEqual(tries.all.count, 2)
        XCTAssertGreaterThan(tries.all[0], 1_000_000)
        XCTAssertLessThanOrEqual(try XCTUnwrap(tries.all.last), 1_000_000)
        XCTAssertEqual(try size(destination), tries.all.last)
        let file = try ExportedMovie.read(destination)
        XCTAssertEqual(retries, [file.frameTimes.count], "the display starts over with the frames the second try writes")
        XCTAssertEqual(file.duration, 1, accuracy: 0.001)
    }
}

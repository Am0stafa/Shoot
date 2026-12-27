import AVFoundation
import XCTest

/// Whatever happens on a screen, every private text that could be read at some
/// point is covered from the first to the last frame that shows any of it.
@MainActor
final class RandomFilmTests: XCTestCase {
    /// Frames of one stretch in which a text was in sight.
    private struct Look { let frame: Int, isReadable: Bool, open: CGRect }

    private func assertCovered(_ seed: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let film = RandomFilm(seed), count = film.frames.count, size = RandomFilm.size, width = Int(size.width)
        let movie = try await TwinFixture.movie(in: directory, size: size, frames: count) { film.draw($1, showing: true, in: $0) }
        let reader = ScreenReaderStub { film.lines(Int(($0 * RandomFilm.fps).rounded())) }
        let request = PrivateInfoSearch.Request(frames: try await MovieFrames.open(movie), kinds: SensitiveTextDetector.defaultKinds)
        let outcome = try await Task.detached {
            try PrivateInfoSearch.run(request, readText: { reader.read($0, $1, $2) }, cancellation: MediaExportCancellation(), progress: { _ in })
        }.value
        XCTAssertFalse(outcome.isReaderFailing)

        // What a film without the private texts shows is where they can be seen.
        let covers = outcome.findings.flatMap(\.covers), shown = SecretPage.context(width, Int(size.height)), hidden = SecretPage.context(width, Int(size.height))
        var looks: [String: [Look]] = [:]
        for index in 0..<count {
            let time = Double(index) / RandomFilm.fps
            film.draw(index, showing: true, in: shown)
            film.draw(index, showing: false, in: hidden)
            let places = covers.filter { $0.span.lowerBound <= time + 0.000_1 && $0.span.upperBound >= time - 0.000_1 }.map { cover -> CGRect in
                let rect = cover.path.rect(at: time)
                return CGRect(x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width, height: rect.height * size.height).insetBy(dx: -0.01, dy: -0.01)
            }
            for secret in film.secrets(index) {
                guard let open = differences(of: shown, and: hidden, in: secret.inSight, but: places) else { continue }
                looks[secret.key, default: []].append(Look(frame: index, isReadable: secret.isReadable, open: open))
            }
        }
        var texts = 0
        for (key, looks) in looks {
            var stretches: [[Look]] = []
            for look in looks {
                if stretches.last?.last?.frame == look.frame - 1 { stretches[stretches.count - 1].append(look) } else { stretches.append([look]) }
            }
            // What is only ever partly in sight can't be read by anyone.
            for stretch in stretches where stretch.contains(where: \.isReadable) {
                texts += 1
                let open = stretch.filter { look in
                    // Less than two letters or four rows of them can't be told from chance.
                    look.open.width >= 14 && look.open.height >= 4 && !outcome.unread.contains { $0.contains(Double(look.frame) / RandomFilm.fps) }
                }
                XCTAssertTrue(open.isEmpty, "film \(seed), \(key), in sight in \(stretch[0].frame)...\(stretch[stretch.count - 1].frame), can be seen in \(open.map(\.frame)): \(open.first?.open ?? .null)")
            }
        }
        XCTAssertGreaterThan(texts, 2, "film \(seed)")
    }

    /// Where two frames differ inside `area` and nothing covers it; nil when they don't.
    private func differences(of a: CGContext, and b: CGContext, in area: CGRect, but places: [CGRect]) -> CGRect? {
        let one = a.data!.assumingMemoryBound(to: UInt32.self), two = b.data!.assumingMemoryBound(to: UInt32.self), width = a.bytesPerRow / 4
        let part = area.integral.intersection(CGRect(x: 0, y: 0, width: a.width, height: a.height))
        var isThere = false, open = CGRect.null
        guard !part.isNull else { return nil }
        for y in Int(part.minY)..<Int(part.maxY) {
            let across = places.filter { $0.minY <= CGFloat(y) && $0.maxY >= CGFloat(y + 1) }
            for x in Int(part.minX)..<Int(part.maxX) where one[y * width + x] != two[y * width + x] {
                isThere = true
                if !across.contains(where: { $0.minX <= CGFloat(x) && $0.maxX >= CGFloat(x + 1) }) { open = open.union(CGRect(x: x, y: y, width: 1, height: 1)) }
            }
        }
        return isThere ? open : nil
    }

    // Each of these has shown something once that no other test did.
    func testWindowsOverPages() async throws { try await assertCovered(308) }
    func testATextThatIsTypedAndDeleted() async throws { try await assertCovered(106) }
    func testPagesThatJumpUnderAWindow() async throws { try await assertCovered(204) }
    func testListsThatFadeIntoEachOther() async throws { try await assertCovered(303) }
}

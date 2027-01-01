import AppKit
import CoreText
import XCTest

/// Who answers when the OCR service is slow, busy, failing, stuck or silent.
/// A search for secrets must get the accurate model's answer whenever there is
/// one to be had, and has to know when there was none.
final class OCRServiceRecoveryTests: XCTestCase {

    /// Stands in for macshotOCR.xpc, in this process but over a real
    /// connection. As in the app, dropping a connection ends its service, and
    /// the next connection starts a new one.
    private nonisolated final class Service: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
        enum Behavior {
            case text, nothing, error
            /// Works until `finishWork()`, then answers with text.
            case working
            case stuck
        }

        /// What it reads, so that a test sees whose answer it got.
        static let text = "read by the service"

        private let listener = NSXPCListener.anonymous()
        private let lock = NSLock()
        private let workIsDone = DispatchSemaphore(value: 0)
        /// For the next requests, whichever service gets them. The last one stays.
        nonisolated(unsafe) private var behaviors: [Behavior]
        nonisolated(unsafe) private var instances: [Instance] = []

        convenience init(_ behaviors: Behavior...) { self.init(behaviors) }

        init(_ behaviors: [Behavior]) {
            self.behaviors = behaviors
            super.init()
            listener.delegate = self
            listener.resume()
        }

        var launches: Int { lock.withLock { instances.count } }

        func finishWork() { workIsDone.signal() }

        /// It keeps this service for as long as it lives.
        func client(_ timing: OCRServiceClient.Timing) -> OCRServiceClient {
            let client = OCRServiceClient(serviceName: "macshotOCR") { _ in NSXPCConnection(listenerEndpoint: self.listener.endpoint) }
            client.setTiming(timing)
            return client
        }

        func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
            let instance = Instance(of: self)
            lock.withLock { instances.append(instance) }
            connection.exportedInterface = NSXPCInterface(with: OCRServiceProtocol.self)
            connection.exportedObject = instance
            connection.resume()
            return true
        }

        private func nextBehavior() -> Behavior {
            lock.withLock { behaviors.count > 1 ? behaviors.removeFirst() : behaviors[0] }
        }

        private nonisolated final class Instance: NSObject, OCRServiceProtocol, @unchecked Sendable {
            private unowned let service: Service
            private let work = DispatchQueue(label: "ocr-service-stand-in")
            /// Requests without an answer. Letting go of one would be an answer.
            nonisolated(unsafe) private var unanswered: [(Data?, String?) -> Void] = []

            init(of service: Service) { self.service = service }

            func processIdentifier(reply: @escaping (Int32) -> Void) { reply(1) }

            func recognize(_ request: Data, pixels: Data, reply: @escaping (Data?, String?) -> Void) {
                nonisolated(unsafe) let reply = reply
                // One at a time, like the real one.
                work.async { [self] in
                    guard unanswered.isEmpty else { return unanswered.append(reply) }
                    func answer(_ texts: [String]) {
                        let lines = texts.map {
                            OCRServiceLine(text: $0, boundingBox: CGRect(x: 0, y: 0, width: 1, height: 1), characterBoxes: [])
                        }
                        reply(try? JSONEncoder().encode(OCRServiceResponse(lines: lines)), nil)
                    }
                    switch service.nextBehavior() {
                    case .text: answer([Service.text])
                    case .nothing: answer([])
                    case .error: reply(nil, "made up by the test")
                    case .working:
                        service.workIsDone.wait()
                        answer([Service.text])
                    case .stuck: unanswered.append(reply)
                    }
                }
            }
        }
    }

    private struct Answer {
        var text = ""
        var route: OCRServiceClient.Route?
    }

    private final class PendingAnswer {
        let client: OCRServiceClient
        let done: XCTestExpectation
        var answer = Answer()
        init(_ client: OCRServiceClient, _ done: XCTestExpectation) {
            self.client = client
            self.done = done
        }
    }

    private func ask(_ client: OCRServiceClient, _ image: CGImage, waits: Bool) -> PendingAnswer {
        let pending = PendingAnswer(client, expectation(description: waits ? "search" : "other request"))
        client.recognize(cgImage: image, preferredLanguages: ["en-US"], waitsForAccurateModel: waits) { lines, _, route in
            DispatchQueue.main.async {
                pending.answer = Answer(text: lines.map(\.text).joined(separator: " "), route: route)
                pending.done.fulfill()
            }
        }
        return pending
    }

    private func answer(_ client: OCRServiceClient, _ image: CGImage, waits: Bool) -> Answer {
        let pending = ask(client, image, waits: waits)
        wait(for: [pending.done], timeout: 60)
        return pending.answer
    }

    private func picture(of text: String) -> CGImage {
        let context = CGContext(data: nil, width: 900, height: 160, bitsPerComponent: 8, bytesPerRow: 900 * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 160))
        context.textPosition = CGPoint(x: 24, y: 70)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 38), .foregroundColor: NSColor.black,
        ])), context)
        return context.makeImage()!
    }

    /// The fast model reads this one well.
    private lazy var invoice = picture(of: "Invoice total due Friday")

    /// Long enough that a busy Mac doesn't run into one that isn't meant.
    private func timing(soft: TimeInterval = 20, hard: TimeInterval = 40, throttle: TimeInterval = 0) -> OCRServiceClient.Timing {
        .init(softTimeout: soft, hardDeadline: hard, fastTimeout: 20, relaunchThrottle: throttle, exitTime: 0.1)
    }

    // MARK: - Slow

    /// After an update of macOS the model compiles for a minute. It does so in parts, and the next one
    /// can come after many answers, with the first picture that needs it.
    func testASearchWaitsForAModelThatIsBeingPrepared() {
        for before in [0, 1, 3] {
            let service = Service(Array(repeating: .text, count: before) + [.working]), client = service.client(timing(soft: 0.2))
            for _ in 0..<before { XCTAssertEqual(answer(client, invoice, waits: true).route, .service) }
            let search = ask(client, invoice, waits: true)
            Thread.sleep(forTimeInterval: 1.2)
            service.finishWork()
            wait(for: [search.done], timeout: 30)
            XCTAssertEqual(search.answer.route, .service)
            XCTAssertEqual(search.answer.text, Service.text)
            XCTAssertEqual(service.launches, 1, "a new service would start compiling all over again")
        }
        XCTAssertGreaterThanOrEqual(OCRServiceClient.Timing().hardDeadline, 100, "a part of it took 30 s on an M1 Max, and two can come in a row")
    }

    func testOnlyASearchWaitsInLineBehindABusyService() {
        let service = Service(.working), client = service.client(timing(soft: 0.2))
        let first = answer(client, invoice, waits: false)
        XCTAssertEqual(first.route, .fastAfterTimeout)
        XCTAssertTrue(first.text.contains("Invoice"), first.text)
        let search = ask(client, invoice, waits: true)
        XCTAssertEqual(answer(client, invoice, waits: false).route, .fastWhileServiceBusy)
        for _ in 0..<2 { service.finishWork() }
        wait(for: [search.done], timeout: 30)
        XCTAssertEqual(search.answer.route, .service)
    }

    /// The service reads one image at a time. Those ahead in the line are no
    /// sign that it is stuck.
    func testASearchIsPatientAsLongAsTheServiceGetsOn() {
        let service = Service(.text, .working), client = service.client(timing(hard: 1.5))
        XCTAssertEqual(answer(client, invoice, waits: true).route, .service)
        let searches = (0..<4).map { _ in ask(client, invoice, waits: true) }
        for _ in searches {
            Thread.sleep(forTimeInterval: 0.6)
            service.finishWork()
        }
        wait(for: searches.map(\.done), timeout: 30)
        XCTAssertEqual(searches.map(\.answer.route), Array(repeating: .service, count: 4))
        XCTAssertEqual(service.launches, 1)
    }

    // MARK: - Failing

    func testASearchAsksANewServiceAfterAFailure() {
        let service = Service(.error, .text), started = Date()
        XCTAssertEqual(answer(service.client(timing(throttle: 1)), invoice, waits: true).route, .service)
        XCTAssertEqual(service.launches, 2)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.9, "launchd wouldn't start one sooner")
        XCTAssertEqual(answer(Service(.error, .text).client(timing()), invoice, waits: false).route, .fastAfterServiceFailure)
    }

    func testASearchLeavesAStuckServiceBehind() {
        let service = Service(.text, .stuck, .text), client = service.client(timing(hard: 2))
        XCTAssertEqual(answer(client, invoice, waits: false).route, .service)
        XCTAssertEqual(answer(client, invoice, waits: true).route, .service)
        XCTAssertEqual(service.launches, 2)
    }

    /// On a busy Mac macOS can take minutes for the model. If a new service started over every time and
    /// got no longer than the last one, that would never come to an end.
    func testASlowServiceIsFollowedByOneThatGetsLonger() {
        let service = Service(.stuck, .working), search = ask(service.client(timing(hard: 1)), invoice, waits: true)
        // The first one is given up after a second. The second one takes a second and a half.
        Thread.sleep(forTimeInterval: 2.6)
        service.finishWork()
        wait(for: [search.done], timeout: 30)
        XCTAssertEqual(search.answer.route, .service)
        XCTAssertEqual(search.answer.text, Service.text)
        XCTAssertEqual(service.launches, 2)
    }

    func testARoughAnswerIsTheLastResortAndSaysSo() {
        for (service, launches) in [(Service(.stuck), 3), (Service(.error), 2)] {
            let last = answer(service.client(timing(hard: 0.5)), invoice, waits: true)
            XCTAssertEqual(last.route?.isAccurate, false)
            XCTAssertTrue(last.text.contains("Invoice"), last.text)
            XCTAssertEqual(service.launches, launches)
        }
    }

    // MARK: - Silent

    func testASearchDoesNotTakeSilenceForAnAnswer() {
        let recovered = Service(.nothing, .text)
        XCTAssertEqual(answer(recovered.client(timing()), invoice, waits: true).text, Service.text)
        XCTAssertEqual(recovered.launches, 2)

        let silent = answer(Service(.nothing).client(timing()), invoice, waits: true)
        XCTAssertEqual(silent.route, .fastAfterEmptyResult)
        XCTAssertEqual(silent.route?.isAccurate, false)
        XCTAssertTrue(silent.text.contains("Invoice"), "what the fast model reads is still of use: \(silent.text)")
    }

    /// The fast model sees a letter or two in many a photo. For a search that
    /// must not mean a new service and an answer in doubt.
    func testALetterOrTwoAreNoReasonToDoubtTheService() {
        let picture = picture(of: "Menu")
        XCTAssertEqual(answer(Service(.nothing).client(timing()), picture, waits: false).route, .fastAfterEmptyResult,
                       "the fast model does see it")
        let service = Service(.nothing)
        let search = answer(service.client(timing()), picture, waits: true)
        XCTAssertEqual(search.route, .service)
        XCTAssertEqual(search.text, "")
        XCTAssertEqual(service.launches, 1)
    }
}

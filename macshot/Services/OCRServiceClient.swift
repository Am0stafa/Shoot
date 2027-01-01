import Foundation
import os
@preconcurrency import Vision

/// Sends text recognition to the macshotOCR XPC service and keeps the app
/// responsive when it gets stuck.
///
/// On macOS 27 an accurate Vision request can block forever, ignore cancel(),
/// and make every later request in the same process queue behind it
/// (FB25403069). A timeout alone only hides that: the app stays poisoned until
/// it is relaunched. So accurate recognition runs in a separate process:
///
/// - Each request gets `softTimeout` to answer. If it doesn't, the caller gets
///   an in-process fast-model result, and further requests go straight to the
///   fast model while the service is busy.
/// - The service keeps working for up to `hardDeadline`, so a first-use model
///   compile (44-66 s observed) can still finish, then ends itself if stuck.
///   launchd starts a fresh process for the next request. The model comes in
///   parts, and macOS compiles each when a picture first needs it: a request
///   can take 30 s long after the first one was answered. Giving the service up
///   meanwhile can mean that the next one starts over.
/// - An error, or no text where the fast model finds some, means the service
///   can't be trusted any more: the connection is dropped, the service exits,
///   and the next request starts a new one.
/// - A rough answer is no use to a search for secrets. Such a caller waits
///   (`waitsForAccurateModel`) for up to `hardDeadline`: while the model compiles,
///   while the service is busy or can't start again yet, and for a new service when
///   one fails. It gets the fast model's answer only when that didn't help either.
///   On a busy Mac the compiling can take minutes. So after a service that was too
///   slow the next one gets longer.
/// - Every answer comes with its `Route`, which says whose it is.
/// - Without the embedded service (unit tests) or if it can't launch, the
///   original in-process path runs instead.
nonisolated final class OCRServiceClient: @unchecked Sendable {

    enum Route: String, Sendable {
        /// The service answered.
        case service
        /// The service found nothing, and the fast model couldn't be asked
        /// whether that is right.
        case serviceEmptyUnchecked
        /// The service didn't answer in time; the fast model did.
        case fastAfterTimeout
        /// An earlier request is still stuck in the service.
        case fastWhileServiceBusy
        /// The service returned an error or its process went away.
        case fastAfterServiceFailure
        /// The service found nothing but the fast model found text.
        case fastAfterEmptyResult
        /// A replaced service can't relaunch yet (launchd's respawn throttle).
        case fastWhileServiceRestarts
        /// No usable service: the original in-process accurate/fast session.
        case inProcess
        /// The same, but its accurate attempt was no use and the fast model
        /// answered.
        case fastInProcess
        /// No usable service on macOS 27 or later, where an accurate request
        /// in this process can hang and take every later request with it:
        /// the fast model only.
        case fastWithoutService

        /// Whether this is what the accurate model reads in the image. The fast
        /// one misreads tokens and misses small text.
        var isAccurate: Bool { self == .service || self == .inProcess }
    }

    struct Timing: Sendable {
        var softTimeout: TimeInterval = 10
        var hardDeadline: TimeInterval = 120
        var fastTimeout: TimeInterval = 10
        /// launchd won't relaunch a job until this long after its last launch.
        var relaunchThrottle: TimeInterval = 10
        /// What a service that was given up needs to exit. A new request sent
        /// at once could still reach it.
        var exitTime: TimeInterval = 0.5
    }

    static let shared = OCRServiceClient(serviceName: embeddedServiceName())

    /// The service's bundle identifier, read from the app bundle so it follows
    /// whatever bundle ID the build variant gives it.
    static func embeddedServiceName(in bundle: Bundle = .main) -> String? {
        let url = bundle.bundleURL.appendingPathComponent("Contents/XPCServices/macshotOCR.xpc")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    let serviceName: String?
    /// Replaced in tests, which have no service.
    private let connect: @Sendable (_ serviceName: String) -> NSXPCConnection

    private let queue = DispatchQueue(label: "com.sw33tlie.macshot.ocr-client", qos: .userInitiated)
    /// Fast fallback reads, one at a time, on a plain GCD thread.
    private let fastQueue = DispatchQueue(label: "com.sw33tlie.macshot.ocr-fast", qos: .userInitiated)

    // All state below is confined to `queue`.
    nonisolated(unsafe) private var timing = Timing()
    nonisolated(unsafe) private var connection: NSXPCConnection?
    nonisolated(unsafe) private var pending: [UInt64: Request] = [:]
    nonisolated(unsafe) private var nextAttempt: UInt64 = 0
    /// A request outlived its soft timeout and the service hasn't answered since.
    nonisolated(unsafe) private var serviceBusy = false
    /// It reads one image at a time, so an answer to one request is a sign of
    /// life for all that wait behind it.
    nonisolated(unsafe) private var lastAnswerAt = Date.distantPast
    /// When the current service process was (approximately) launched: the
    /// first message after a new connection or after the process ended.
    nonisolated(unsafe) private var serviceLaunchedAt: Date?
    /// After a replacement, requests sent before this would wait for launchd.
    nonisolated(unsafe) private var relaunchAllowedAt: Date?
    /// Failures that came back before the soft timeout, with no answer since.
    /// Three in a row means the service can't run here; use the in-process path.
    nonisolated(unsafe) private var consecutiveQuickFailures = 0
    nonisolated(unsafe) private var disabled = false
    /// Bumped whenever this client drops its own connection. A request sent
    /// on an older connection fails because of that, not because the service
    /// can't run, so its failure must not count towards `disabled`.
    nonisolated(unsafe) private var connectionGeneration: UInt64 = 0
    /// Set when this client replaced the service. The first failure after
    /// that can be a request that reached the old process as it exited.
    nonisolated(unsafe) private var replacedSinceLastAnswer = false
    #if OCR_FAULT_INJECTION
    nonisolated(unsafe) private var nextDebugBehavior: String?
    #endif

    private struct Request {
        let image: CGImage
        let packed: (data: Data, width: Int, height: Int, bytesPerRow: Int)
        let languages: [String]
        let includeCharacterBoxes: Bool
        let emptyIsPlausible: Bool
        let waitsForAccurateModel: Bool
        /// Whether it may ask one more service after one that failed.
        var hasSecondChance: Bool
        /// How many services haven't answered it in time.
        var slowServices = 0
        var sentAt = Date.distantPast
        let finish: Finish
    }

    /// Calls the caller's completion once, off the client queue.
    private final class Finish: @unchecked Sendable {
        private var completion: (([OCRTextObservation], Error?, Route) -> Void)?
        private let lock = NSLock()
        init(_ completion: @escaping ([OCRTextObservation], Error?, Route) -> Void) { self.completion = completion }
        func callAsFunction(_ lines: [OCRTextObservation], _ error: Error?, _ route: Route) {
            lock.lock()
            let callback = completion
            completion = nil
            lock.unlock()
            guard let callback else { return }
            if route != .service { Log.ocr.notice("Text was not read by the service: \(route.rawValue, privacy: .public)") }
            DispatchQueue.global(qos: .userInitiated).async { callback(lines, error, route) }
        }
    }

    init(serviceName: String?,
         connect: @escaping @Sendable (_ serviceName: String) -> NSXPCConnection = { NSXPCConnection(serviceName: $0) }) {
        self.serviceName = serviceName
        self.connect = connect
    }

    func setTiming(_ timing: Timing) {
        queue.sync { self.timing = timing }
    }

    #if OCR_FAULT_INJECTION
    /// Probe hook: the next service request hangs, returns nothing, or fails.
    func injectNextServiceBehavior(_ behavior: String) {
        queue.sync { nextDebugBehavior = behavior }
    }
    #endif

    /// The current service process, for diagnostics and the probe.
    func serviceProcessIdentifier(_ completion: @escaping (Int32?) -> Void) {
        queue.async { [self] in
            guard let proxy = proxy(errorHandler: { _ in completion(nil) }) else { completion(nil); return }
            proxy.processIdentifier { completion($0) }
        }
    }

    func recognize(cgImage: CGImage,
                   preferredLanguages: [String] = VisionOCR.userLanguages(),
                   includeCharacterBoxes: Bool = false,
                   emptyIsPlausible: Bool = false,
                   waitsForAccurateModel: Bool = false,
                   completion: @escaping ([OCRTextObservation], Error?, Route) -> Void) {
        let finish = Finish(completion)
        guard serviceName != nil else {
            runInProcess(cgImage, finish: finish)
            return
        }
        // Packing a large capture takes a moment; keep it off the client queue.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let packed = OCRServicePixels.pack(cgImage)
            queue.async { [self] in
                guard let packed else {
                    runWithoutService(cgImage, languages: preferredLanguages, finish: finish)
                    return
                }
                start(Request(image: cgImage, packed: packed, languages: preferredLanguages,
                              includeCharacterBoxes: includeCharacterBoxes, emptyIsPlausible: emptyIsPlausible,
                              waitsForAccurateModel: waitsForAccurateModel, hasSecondChance: waitsForAccurateModel,
                              finish: finish))
            }
        }
    }

    // MARK: - Request lifecycle (on `queue`)

    private func start(_ request: Request) {
        if disabled {
            runWithoutService(request.image, languages: request.languages, finish: request.finish)
            return
        }
        if serviceBusy, !request.waitsForAccurateModel {
            answerFast(request, .fastWhileServiceBusy)
            return
        }
        if let allowed = relaunchAllowedAt {
            let wait = allowed.timeIntervalSinceNow
            if wait > 0 {
                if request.waitsForAccurateModel {
                    queue.asyncAfter(deadline: .now() + wait) { [self] in start(request) }
                } else {
                    answerFast(request, .fastWhileServiceRestarts)
                }
                return
            }
            relaunchAllowedAt = nil
        }

        nextAttempt &+= 1
        let attempt = nextAttempt
        var debugBehavior: String?
        #if OCR_FAULT_INJECTION
        debugBehavior = nextDebugBehavior
        nextDebugBehavior = nil
        #endif
        let packed = request.packed
        let message = OCRServiceRequest(width: packed.width, height: packed.height, bytesPerRow: packed.bytesPerRow,
                                        accurate: true, preferredLanguages: request.languages,
                                        includeCharacterBoxes: request.includeCharacterBoxes,
                                        hardDeadline: deadline(for: request), debugBehavior: debugBehavior)
        let generation = connectionGeneration
        guard let messageData = try? JSONEncoder().encode(message),
              let proxy = proxy(errorHandler: { [weak self] error in
                  self?.queue.async { self?.serviceFailed(error, attempt: attempt, generation: generation) }
              }) else {
            runWithoutService(request.image, languages: request.languages, finish: request.finish)
            return
        }

        var sent = request
        sent.sentAt = Date()
        pending[attempt] = sent
        if serviceLaunchedAt == nil { serviceLaunchedAt = Date() }
        queue.asyncAfter(deadline: .now() + timing.softTimeout) { [weak self] in
            self?.softTimeoutExpired(attempt: attempt)
        }
        if request.waitsForAccurateModel {
            queue.asyncAfter(deadline: .now() + deadline(for: request)) { [weak self] in
                self?.checkForProgress(attempt: attempt)
            }
        }
        proxy.recognize(messageData, pixels: packed.data) { [weak self] data, message in
            self?.queue.async { self?.serviceReplied(attempt: attempt, data: data, message: message) }
        }
    }

    private func serviceReplied(attempt: UInt64, data: Data?, message: String?) {
        // Any answer means the service is responsive again.
        serviceBusy = false
        lastAnswerAt = Date()
        consecutiveQuickFailures = 0
        replacedSinceLastAnswer = false
        guard let request = pending.removeValue(forKey: attempt) else { return } // already answered by fast

        guard message == nil, let data,
              let response = try? JSONDecoder().decode(OCRServiceResponse.self, from: data) else {
            replaceService()
            if !askNewService(request) { answerFast(request, .fastAfterServiceFailure) }
            return
        }
        let lines = response.lines.map { line in
            OCRTextObservation(text: line.text, boundingBox: line.boundingBox, substringBounds: { range in
                OCRCharacterBoxes.union(text: line.text, boxes: line.characterBoxes, range: range)
            })
        }
        if request.emptyIsPlausible || Self.containsText(lines) {
            request.finish(lines, nil, .service)
            return
        }
        // Nothing found: either there's no text, or the accurate model has
        // failed silently (seen on macOS 27). Ask the fast model.
        runFast(request.image, languages: request.languages) { [weak self] result, error in
            // It sees a letter or two in one photo of eleven. For those a search
            // must not replace the service and end in doubt.
            let isText = request.waitsForAccurateModel ? Self.letterCount(in: result) >= 6 : Self.containsText(result)
            guard isText else {
                request.finish(lines, nil, error == nil ? .service : .serviceEmptyUnchecked)
                return
            }
            guard let self else { return request.finish(result, nil, .fastAfterEmptyResult) }
            self.queue.async {
                self.replaceService()
                if !self.askNewService(request) { request.finish(result, nil, .fastAfterEmptyResult) }
            }
        }
    }

    private func softTimeoutExpired(attempt: UInt64) {
        guard let request = pending[attempt] else { return }
        serviceBusy = true
        guard !request.waitsForAccurateModel else { return }
        pending[attempt] = nil
        answerFast(request, .fastAfterTimeout)
    }

    /// Even a request that waits gives up on a service that has been silent
    /// for too long.
    private func checkForProgress(attempt: UInt64) {
        guard let request = pending[attempt] else { return }
        let left = max(request.sentAt, lastAnswerAt).addingTimeInterval(deadline(for: request)).timeIntervalSinceNow
        guard left <= 0 else {
            queue.asyncAfter(deadline: .now() + left) { [weak self] in self?.checkForProgress(attempt: attempt) }
            return
        }
        pending[attempt] = nil
        replaceService()
        if !askNewService(request, wasTooSlow: true) { answerFast(request, .fastAfterTimeout) }
    }

    /// The service process went away (crash, its own deadline, or replacement)
    /// or never launched.
    private func serviceFailed(_ error: Error, attempt: UInt64, generation: UInt64) {
        // This client dropped that connection itself (a replacement while
        // this request was still queued behind another): the current service
        // is not to blame, so neither its launch time nor the failure count
        // change.
        guard generation == connectionGeneration else {
            guard let request = pending.removeValue(forKey: attempt) else { return }
            if !askNewService(request) { answerFast(request, .fastAfterServiceFailure) }
            return
        }
        serviceEnded()
        // A request already answered by the fast model (a hang that hit the
        // service's own deadline) is expected and doesn't count.
        guard let request = pending.removeValue(forKey: attempt) else { return }
        if replacedSinceLastAnswer {
            // Possibly sent to the replaced process as it exited.
            replacedSinceLastAnswer = false
        } else if Date().timeIntervalSince(request.sentAt) < timing.softTimeout {
            consecutiveQuickFailures += 1
        }
        if consecutiveQuickFailures >= 3 {
            disabled = true
            dropConnection()
        }
        // One that reaches its deadline ends itself.
        let wasTooSlow = Date().timeIntervalSince(request.sentAt) >= deadline(for: request) * 0.9
        if disabled {
            runWithoutService(request.image, languages: request.languages, finish: request.finish)
        } else if !askNewService(request, wasTooSlow: wasTooSlow) {
            answerFast(request, .fastAfterServiceFailure)
        }
    }

    /// How long a service may take for a request. When the last one was too slow, it was
    /// stuck, or macOS needs more time for the model.
    private func deadline(for request: Request) -> TimeInterval { timing.hardDeadline * TimeInterval(1 + request.slowServices) }

    /// Sends a request that waits for the accurate model to the next service.
    /// False for any other, and for one that has tried often enough.
    private func askNewService(_ request: Request, wasTooSlow: Bool = false) -> Bool {
        var next = request
        if wasTooSlow {
            guard request.waitsForAccurateModel, request.slowServices < 2 else { return false }
            next.slowServices += 1
        } else {
            guard request.hasSecondChance else { return false }
            next.hasSecondChance = false
        }
        queue.asyncAfter(deadline: .now() + timing.exitTime) { [self] in start(next) }
        return true
    }

    /// Drop the connection; the service exits when it notices, and the next
    /// request gets a new process.
    private func replaceService() {
        dropConnection()
        replacedSinceLastAnswer = true
        serviceEnded()
    }

    private func dropConnection() {
        guard let connection else { return }
        connectionGeneration &+= 1
        self.connection = nil
        connection.invalidate()
    }

    /// The service process is gone or going. If it was young, launchd will
    /// hold back its successor; answer from the fast model until then rather
    /// than leave the user waiting on a request launchd is sitting on.
    private func serviceEnded() {
        serviceBusy = false
        if let launched = serviceLaunchedAt {
            let allowed = launched.addingTimeInterval(timing.relaunchThrottle)
            if allowed > Date() { relaunchAllowedAt = max(allowed, relaunchAllowedAt ?? allowed) }
        }
        serviceLaunchedAt = nil
    }

    private func proxy(errorHandler: @escaping (Error) -> Void) -> OCRServiceProtocol? {
        guard let serviceName, !disabled else { return nil }
        if connection == nil {
            let connection = connect(serviceName)
            connection.remoteObjectInterface = NSXPCInterface(with: OCRServiceProtocol.self)
            connection.interruptionHandler = { [weak self] in
                // The process ended; the next message relaunches it.
                self?.queue.async { self?.serviceEnded() }
            }
            let identity = ObjectIdentifier(connection)
            connection.invalidationHandler = { [weak self] in
                self?.queue.async {
                    guard let self, let current = self.connection, ObjectIdentifier(current) == identity else { return }
                    self.connection = nil
                }
            }
            connection.resume()
            self.connection = connection
        }
        return connection?.remoteObjectProxyWithErrorHandler(errorHandler) as? OCRServiceProtocol
    }

    // MARK: - Fallbacks

    private func answerFast(_ request: Request, _ route: Route) {
        runFast(request.image, languages: request.languages) { request.finish($0, $1, route) }
    }

    private func runFast(_ image: CGImage, languages: [String],
                         completion: @escaping ([OCRTextObservation], Error?) -> Void) {
        let once = Finish { lines, error, _ in completion(lines, error) }
        let timeout = timing.fastTimeout
        fastQueue.async {
            let result = VisionOCR.recognizeWithLegacyAPI(cgImage: image, recognitionLevel: .fast,
                                                          preferredLanguages: languages)
            switch result {
            case .success(let lines): once(lines, nil, .service)
            case .failure(let error): once([], error, .service)
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
            once([], OCRRecognitionSession.Failure.timedOut, .service)
        }
    }

    /// Used when the service can't be used. Before macOS 27 that is the
    /// original in-process session; on macOS 27 an accurate request in this
    /// process can block forever and poison every later one (FB25403069),
    /// so only the fast model runs.
    private func runWithoutService(_ image: CGImage, languages: [String], finish: Finish) {
        if Self.inProcessAccurateIsUnsafe {
            runFast(image, languages: languages) { finish($0, $1, .fastWithoutService) }
        } else {
            runInProcess(image, finish: finish)
        }
    }

    static var inProcessAccurateIsUnsafe: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    private func runInProcess(_ image: CGImage, finish: Finish) {
        VisionOCR.performTextRecognitionInProcess(cgImage: image) { lines, error, isAccurate in
            finish(lines, error, isAccurate ? .inProcess : .fastInProcess)
        }
    }

    private static func letterCount(in lines: [OCRTextObservation]) -> Int {
        lines.reduce(0) { $0 + $1.text.filter { $0.isLetter || $0.isNumber }.count }
    }

    private static func containsText(_ lines: [OCRTextObservation]) -> Bool {
        lines.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

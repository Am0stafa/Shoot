import IOKit
import XCTest

/// Whether a failed accurate text request is a failure of macshot or of the
/// Mac the tests run on. Tests that use the accurate model note every result
/// here and report a failure through `reportFailure`.
///
/// macOS 27 builds the accurate text model for the Neural Engine only, so
/// a Mac without one, such as the virtual machines GitHub's macOS 27
/// runners are, fails every accurate request with unknownError ("No
/// available backends on platform [universal] for compute units ane").
/// That says nothing about macshot: those tests skip there, but only while
/// no accurate request has succeeded in this run. Where the model loads, a
/// later failure is still a failure (the first-succeeds-then-fails bug), and
/// on a Mac with a Neural Engine every failure is.
nonisolated enum AccurateTextModel {

    private static let mayBeMissing: Bool = {
        var inVirtualMachine: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let isVirtual = sysctlbyname("kern.hv_vmm_present", &inVirtualMachine, &size, nil, 0) == 0
            && inVirtualMachine == 1
        let neuralEngine = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("H11ANEIn"))
        defer { if neuralEngine != 0 { IOObjectRelease(neuralEngine) } }
        return isVirtual || neuralEngine == 0
    }()

    private static let lock = NSLock()
    /// Set once an accurate request succeeds: the model runs here.
    nonisolated(unsafe) private static var hasRun = false
    nonisolated(unsafe) private static var lastError: Error?

    /// Call it for every accurate request, from any thread.
    static func note<Lines>(_ result: Result<Lines, Error>) {
        lock.lock()
        defer { lock.unlock() }
        switch result {
        case .success: hasRun = true
        case .failure(let error): lastError = error
        }
    }

    /// Fails the test, or skips it where the model can't run.
    static func reportFailure(_ description: String, file: StaticString = #filePath, line: UInt = #line) throws {
        lock.lock()
        let (hasRun, error) = (hasRun, lastError)
        lock.unlock()
        // Without an error from the model, something else went wrong.
        if mayBeMissing, !hasRun, let error {
            throw XCTSkip("The accurate text model can't run on this Mac (no Neural Engine): \(error)")
        }
        XCTFail("\(description) failed: \(error.map { "\($0)" } ?? "no error from the text model")", file: file, line: line)
    }
}

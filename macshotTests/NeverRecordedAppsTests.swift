import XCTest

/// Which running processes the never-record list covers.
final class NeverRecordedAppsTests: XCTestCase {
    private typealias Process = NeverRecordedApps.Process

    private let vault = Process(pid: 1, bundleID: "com.example.vault", name: "Vault", path: "/Applications/Vault.app")
    private let vaultMenuBarItem = Process(pid: 2, bundleID: "com.example.vault.menu", name: "Vault Menu",
                                           path: "/Applications/Vault.app/Contents/Library/LoginItems/Menu.app", isAccessory: true)
    private let studio = Process(pid: 3, bundleID: "com.example.studio", name: "Studio", path: "/Applications/Studio.app")
    private let simulator = Process(pid: 4, bundleID: "com.example.simulator", name: "Simulator",
                                    path: "/Applications/Studio.app/Contents/Developer/Simulator.app")
    private let vaultBeta = Process(pid: 5, bundleID: "com.example.vault.beta", name: "Vault Beta",
                                    path: "/Applications/Vault.app Beta.app", isAccessory: true)
    private lazy var running = [vault, vaultMenuBarItem, studio, simulator, vaultBeta]

    private func names(_ list: Set<String>, installed: [String: String] = [:], in running: [Process]? = nil) -> [String] {
        NeverRecordedApps(bundleIDs: list, installed: installed).matches(in: running ?? self.running).map {
            "\($0.pid) \($0.appName)\($0.isHelper ? " helper" : "")"
        }
    }

    func testAnAppCoversItsHelpersAndNothingElse() {
        XCTAssertEqual(names(["com.example.vault"]), ["1 Vault", "2 Vault helper"])
        XCTAssertEqual(names(["com.example.vault.beta"]), ["5 Vault Beta"])
        XCTAssertEqual(names([]), [])
        XCTAssertEqual(names(["com.example.not-running"]), [])
    }

    /// Hiding Xcode must not hide the iOS app being demonstrated.
    func testAnAppWithADockIconOfItsOwnIsAnotherApp() {
        XCTAssertEqual(names(["com.example.studio"]), ["3 Studio"])
        XCTAssertEqual(names(["com.example.simulator"]), ["4 Simulator"])
    }

    /// Its menu bar item can run without the app.
    func testAHelperIsFoundWhileItsAppIsNotRunning() {
        let alone = [vaultMenuBarItem, studio]
        XCTAssertEqual(names(["com.example.vault"], installed: ["/Applications/Vault.app": "Vault"], in: alone), ["2 Vault helper"])
        XCTAssertEqual(names(["com.example.vault"], in: alone), [], "nothing says where the app is")
    }

    func testWhatDrawsTheDesktopIsNeverMatched() {
        let dock = Process(pid: 9, bundleID: "com.apple.dock", name: "Dock", path: "/System/Library/CoreServices/Dock.app")
        XCTAssertEqual(names(["com.apple.dock"], in: [dock]), [])
    }

    func testEachAppIsNamedOnce() {
        let matches = NeverRecordedApps(bundleIDs: ["com.example.vault", "com.example.studio"], installed: [:]).matches(in: running)
        XCTAssertEqual(NeverRecordedApps.names(of: matches), ["Studio", "Vault"])
    }

    /// The list of this Mac, read for real: this test is one of its processes.
    func testRunningProcessesAreDescribed() throws {
        let all = NeverRecordedApps.runningProcesses()
        let finder = try XCTUnwrap(all.first { $0.bundleID == "com.apple.finder" }, "Finder always runs in a login session")
        XCTAssertFalse(finder.name.isEmpty)
        XCTAssertEqual(finder.path, "/System/Library/CoreServices/Finder.app")
        XCTAssertFalse(finder.isAccessory)
        XCTAssertEqual(NeverRecordedApps.name(ofAppAt: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
            .hasSuffix(".app"), false)
    }
}

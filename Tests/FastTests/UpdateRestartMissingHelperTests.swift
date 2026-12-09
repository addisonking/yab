import AppKit
import Combine
import XCTest
@testable import Fast
@testable import YabUpdate

/// This uses the existing button and real missing-executable failure, so the
/// same test can run unchanged on the base commit before the recovery exists.
@MainActor
final class UpdateRestartMissingHelperTests: XCTestCase {
    override func setUpWithError() throws {
        guard Store.testing, Store.world != nil, Store.settings !== UserDefaults.standard else {
            throw NSError(domain: "UpdateRestartMissingHelperTests.isolation", code: 1)
        }
    }

    func testAHelperThatCannotStartRestoresTheUpdateButton() async throws {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/YabUpdater")
        guard !FileManager.default.fileExists(atPath: helper.path) else {
            XCTFail("Run in the isolated AppKit unit-test host, which has no updater helper")
            return
        }
        let news = UpdateNews.shared
        guard news.phase == .none else {
            XCTFail("The isolated unit-test host must not have a live update notice")
            return
        }
        let expectedFailure: String
        do {
            try Relaunch.start(bundle: Bundle.main.bundleURL)
            XCTFail("The isolated host must reject its genuinely missing helper")
            return
        } catch {
            // Preserve the actual launch-error mapping on this toolchain/OS.
            expectedFailure = Update.Failure.reason(error)
        }
        let wasLeaving = Links.leaving
        let restarting = Store.settings.object(forKey: "update.restarting")
        let failure = Store.settings.object(forKey: Update.Failure.key)
        defer {
            news.bench("none")
            Links.leaving = wasLeaving
            Store.settings.set(restarting, forKey: "update.restarting")
            Store.settings.set(failure, forKey: Update.Failure.key)
        }
        news.bench("ready")
        let recovered = expectation(description: "The failed restart returns to Update")
        let observation = news.$phase.dropFirst().sink { phase in
            if phase == .ready(version: "1.2") { recovered.fulfill() }
        }
        defer { observation.cancel() }
        let browser = Browser(windowID: UUID())
        defer { browser.everyTab.forEach { $0.close() } }
        news.press(in: browser)
        // Positive control: pressing really entered the old restarting path.
        XCTAssertEqual(news.phase, .restarting(version: "1.2"))
        XCTAssertTrue(Store.settings.bool(forKey: "update.restarting"))
        await fulfillment(of: [recovered], timeout: 3)
        XCTAssertEqual(news.phase, .ready(version: "1.2"))
        XCTAssertNil(Store.settings.object(forKey: "update.restarting"))
        XCTAssertEqual(Links.leaving, wasLeaving)
        XCTAssertEqual(Update.Failure.pending(in: Store.settings), expectedFailure)
    }

    /// Control the real Process.runValidated success branch without asking
    /// this test host to quit, install or reopen an application.
    func testAnAcceptedHelperStartDoesNotUndoTheRestartingState() throws {
        let news = UpdateNews.shared
        guard news.phase == .none else {
            XCTFail("The isolated unit-test host must not have a live update notice")
            return
        }
        let restarting = Store.settings.object(forKey: "update.restarting")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("restart-control-" + UUID().uuidString)
        defer {
            news.bench("none")
            Store.settings.set(restarting, forKey: "update.restarting")
            try? FileManager.default.removeItem(at: root)
        }
        let macos = root.appendingPathComponent("Control.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        // An actual executable in an owned disposable bundle exercises launch
        // validation and spawning. It does not stand in for an update install.
        try FileManager.default.createSymbolicLink(at: macos.appendingPathComponent("YabUpdater"),
                                                   withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
        news.bench("restarting")
        Store.settings.set(true, forKey: "update.restarting")
        XCTAssertNoThrow(try Relaunch.start(bundle: root.appendingPathComponent("Control.app")))
        XCTAssertEqual(news.phase, .restarting(version: "1.2"))
        XCTAssertTrue(Store.settings.bool(forKey: "update.restarting"))
    }
}

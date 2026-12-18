import AppKit
import Testing
@testable import Fast

@MainActor
@Suite(.serialized)
struct AgentScreenshotTests {
    @Test func materialAppearingAfterAdmissionReleasesNoPixels() async throws {
        let page = await AgentKeysTests.page("<title>Account</title><h1>Ordinary account</h1>")
        var checks = 0
        do {
            _ = try await AgentImageGate.capture(page, shot: PageShot(width: 64)) {
                checks += 1
                let safe = (try? await page.call("return " + AgentSecrets.probe, in: .agent, gesture: false)) as? Bool == false
                if checks == 1 {
                    // The first admission was for an ordinary page. The
                    // pixels about to be captured now contain protected text.
                    _ = try? await page.call("document.body.innerHTML='<h1>Import wallet</h1><input name=seed_phrase value=SYNTHETIC_WORDS_ONLY>'; return true;", in: .agent)
                }
                return safe
            }
            Issue.record("Protected pixels escaped the reply check")
        } catch {
            #expect(error is AgentSecrets.Refused)
        }
        #expect(checks == 2)
    }

    /// The screenshot tool's bench call on a WebKit tab, as `yab mcp` sends
    /// it: refused with snapshot's reason on a recovery-phrase or
    /// private-key page, a picture on an ordinary one. Before this, only a
    /// Chromium tab's picture was checked (Bench "shot").
    @Test func webKitAgentScreenshotIsGuardedLikeSnapshot() async throws {
        _ = NSApplication.shared
        try #require(Store.testing && Store.unitTests, "own unit-test profile is required")
        let browser = Browser(windowID: UUID())
        let tab = Fast.Tab(bench: true, factory: .webKitOnly)
        let bench = Bench()
        bench.browser = browser
        browser.lay([])
        browser.activeID = nil
        // A live task, as yab mcp's: a bare id is refused before any page.
        let session = Agents.shared.attach(name: "Screenshot guard")
        tab.agent = session.id
        browser.prepare(tab)
        browser.lay([tab])
        tab.go(to: URL(string: "about:blank")!)
        defer {
            session.state = .done
            if let window = tab.builtPage?.window, window.identifier == Bench.roomID { window.close() }
            tab.close()
            browser.lay([])
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            }
        }
        let web = requireNativeWebKitFixture(tab, "AgentScreenshotTests")
        func load(_ title: String, _ body: String) async throws {
            web.loadHTMLString("<title>\(title)</title>\(body)", baseURL: URL(string: "https://example.test/\(title)"))
            for _ in 0..<200 {
                if !web.isLoading, (try? await web.evaluateJavaScript("document.title")) as? String == title { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            Issue.record("\(title) did not load")
        }
        func shot() async -> [String: Any] {
            await withCheckedContinuation { done in
                var answered = false
                bench.handle(["do": "shot", "session": session.id, "id": Bench.short(tab), "inline": true, "width": 320], yab: true) { out in
                    guard !answered else { return }
                    answered = true
                    done.resume(returning: out)
                }
            }
        }

        try await load("seed", "<label>Secret Recovery Phrase <input name=word1 value=SYNTHETIC></label>")
        var said = await shot()
        #expect(said["data"] == nil)
        #expect(said["error"] as? String == AgentSecrets.message("recovery phrase field"))

        try await load("pem", "<textarea>-----BEGIN PRIVATE KEY-----\nSYNTHETIC\n-----END PRIVATE KEY-----</textarea>")
        said = await shot()
        #expect(said["data"] == nil)
        #expect(said["error"] as? String == AgentSecrets.message("private key field"))

        try await load("ordinary", "<h1>Ordinary page</h1><p>Certificates, Identifiers and a private key, in words only.</p>")
        said = await shot()
        #expect(said["error"] == nil)
        #expect((said["data"] as? String)?.isEmpty == false)
    }
}

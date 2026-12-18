import AppKit
import Testing
@testable import Fast

/// A pin or a kept tab is never left out of its row: on a page no row can
/// hold, or with no page at all, it is written at its home and comes back
/// after a relaunch ("The pinned tabs and other open tabs get deleted
/// often when I restart the browser", Yab Alpha, 2026-12).
@MainActor
@Suite(.serialized)
struct SessionKeepsPinsTests {
    private func world() -> (Browser, () -> Void) {
        let id = UUID(), browser = Browser(windowID: id)
        return (browser, {
            for tab in browser.tabs + browser.parkedTabs { tab.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        })
    }

    private func relaunch(_ browser: Browser) -> [Tab] {
        browser.writeSession(now: true)
        Session.settle()
        for tab in browser.tabs { tab.close() }
        browser.lay([])
        return browser.loadRow(Space.firstID).tabs
    }

    @Test func aPinWithNoPageComesBackAtItsHome() {
        let (browser, done) = world()
        defer { done() }
        let home = URL(string: "https://mail.example.com/inbox")!
        let pin = Tab(), page = Tab()
        browser.prepare(pin)
        browser.prepare(page)
        // Its page gone, no address left: a pin as a crashed or never
        // loaded page leaves it.
        pin.pin = "M"
        pin.home = home
        page.restore(url: URL(string: "https://example.com/")!, title: "Example")
        browser.lay([pin, page])
        browser.activeID = page.id
        let back = relaunch(browser)
        defer { for tab in back { tab.close() } }
        #expect(back.count == 2)
        #expect(back.first?.pin == "M")
        #expect(back.first?.pending == home)
    }

    @Test func aKeptTabOnAPageNoRowHoldsComesBackAtItsHome() {
        let (browser, done) = world()
        defer { done() }
        let home = URL(string: "https://docs.example.com/plan")!
        let kept = Tab(), loose = Tab(), page = Tab()
        for tab in [kept, loose, page] { browser.prepare(tab) }
        kept.restore(url: home, title: "Plan")
        kept.kept = true
        // Gone on to a page the session never writes.
        kept.restore(url: URL(string: "data:text/html,later")!, title: "Later")
        loose.restore(url: URL(string: "data:text/html,loose")!, title: "Loose")
        page.restore(url: URL(string: "https://example.com/")!, title: "Example")
        browser.lay([kept, loose, page])
        browser.activeID = page.id
        let back = relaunch(browser)
        defer { for tab in back { tab.close() } }
        // The kept one at its home; a tab of today's on such a page is
        // still left out, as it always was.
        #expect(back.count == 2)
        #expect(back.first?.kept == true)
        #expect(back.first?.pending == home)
        #expect(!back.contains { $0.pending?.scheme == "data" })
    }

    @Test func aPinOnAWritablePageKeepsThatPage() {
        let (browser, done) = world()
        defer { done() }
        let pin = Tab()
        browser.prepare(pin)
        pin.restore(url: URL(string: "https://example.com/start")!, title: "Start")
        pin.pin = "S"
        pin.restore(url: URL(string: "https://example.com/elsewhere")!, title: "Elsewhere")
        #expect(Session.address(of: pin) == URL(string: "https://example.com/elsewhere"))
        #expect(pin.home == URL(string: "https://example.com/start"))
        pin.close()
    }

    @Test func pinningATabAStoppedAgentLeftMakesItYours() {
        let (browser, done) = world()
        defer { done() }
        let tab = Tab(bench: true)
        browser.prepare(tab)
        tab.restore(url: URL(string: "https://example.com/found")!, title: "Found")
        browser.lay([tab])
        #expect(tab.agent == nil)
        _ = browser.pin(tab)
        #expect(tab.pin != nil)
        #expect(!tab.bench)
        let back = relaunch(browser)
        defer { for tab in back { tab.close() } }
        #expect(back.contains { $0.pin != nil && $0.pending == URL(string: "https://example.com/found") })
    }
}

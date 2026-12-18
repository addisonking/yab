import AppKit
import Testing
@testable import Fast

/// `show` and `handoff` with no window of Yab's on screen: woken hidden for
/// agents, or with the last window closed. The tab was selected in a window
/// nobody saw, so the person never saw the page, or the line at its foot.
@MainActor @Suite(.serialized)
struct AgentShowOnScreenTests {
    /// The first window with a tab on a.example, then closed: kept, out of
    /// sight, with its tabs, as BrowserWindows keeps it.
    private func closedWindow(_ body: (_ browser: Browser, _ window: NSWindow, _ tab: Tab) throws -> Void) throws {
        try #require(Store.testing && Store.unitTests && Store.settings !== UserDefaults.standard)
        let browser = Browser()
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 800, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        BrowserWindows.shared.register(window, for: browser)
        window.orderFront(nil)
        let tab = Tab()
        tab.restore(url: URL(string: "https://a.example.test/sign-in")!, title: "Sign in")
        browser.lay(browser.tabs + [tab])
        browser.activeID = tab.id
        defer {
            if tab.handoff != nil { Agents.shared.handBack(tab) }
            browser.tabs.forEach { $0.close() }
            window.close()
            BrowserWindows.shared.forgetForTests(browser)
            browser.letGo()
        }
        window.close()
        #expect(!window.isVisible)
        try body(browser, window, tab)
    }

    @Test func showPutsTheClosedWindowBackOnScreen() throws {
        try closedWindow { browser, window, tab in
            var said: [String: Any] = [:]
            Bench().handleAgentShow(AgentCall(bench: Bench(), verb: "agent-show", request: ["id": Bench.short(tab)], browser: browser) { said = $0 })
            #expect(said["error"] == nil)
            #expect(window.isVisible)
            #expect(browser.activeID == tab.id)
        }
    }

    /// A handoff from an agent the person let into the tab, as a terminal
    /// agent's is.
    private func handoff(_ tab: Tab, in browser: Browser, optional: Bool = false) -> [String: Any] {
        let session = Agents.shared.attach(name: "Probe")
        tab.allowed.insert(session.id)
        defer {
            tab.allowed.remove(session.id)
            session.state = .done
        }
        var said: [String: Any] = [:]
        var request: [String: Any] = ["id": Bench.short(tab), "reason": "Sign in to a.example", "session": session.id]
        if optional { request["optional"] = true }
        Bench().handleHandoff(AgentCall(bench: Bench(), verb: "handoff", request: request, browser: browser) { said = $0 })
        return said
    }

    @Test func aHandoffPutsTheClosedWindowBackOnScreen() throws {
        try closedWindow { browser, window, tab in
            let said = handoff(tab, in: browser)
            #expect(said["ok"] as? Bool == true, "\(said)")
            #expect(tab.handoff != nil)
            #expect(window.isVisible)
            #expect(browser.activeID == tab.id)
        }
    }

    /// What the task can do without doesn't bring Yab forward: the line
    /// waits for the person, and the task goes on.
    @Test func anOptionalHandoffLeavesYabWhereItIs() throws {
        try closedWindow { browser, window, tab in
            let said = handoff(tab, in: browser, optional: true)
            #expect(said["ok"] as? Bool == true, "\(said)")
            #expect(!window.isVisible)
        }
    }
}

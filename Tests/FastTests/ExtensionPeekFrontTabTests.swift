import AppKit
import Foundation
import Testing
import WebKit
@testable import Fast

/// A peek is the tab in front of its window while it is up. A password
/// manager finds the site you are on with tabs.query({active: true,
/// currentWindow: true}), as Bitwarden does, and was handed the page under
/// the peek: it offered that site's logins for the peek's sign-in form, and
/// only found the right ones once the peek was kept as a tab.
@MainActor
@Suite(.serialized)
struct ExtensionPeekFrontTabTests {
    private static func page(_ name: String) -> URL {
        URL(string: "http://127.0.0.1:9/\(name)")!
    }

    private static func call(_ web: WKWebView, _ body: String) async throws -> [String: Any] {
        let value = try await web.callAsyncJavaScript(body, contentWorld: .page)
        let text = try #require(value as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    /// A window with one tab, `under`, a loaded extension with the tabs
    /// permission, and one of its own pages (`probe`) to ask chrome.tabs from.
    @MainActor
    final class World {
        let folder: URL
        let owner: Extensions
        let context: WKWebExtensionContext
        let browser: Browser
        let probe: WKWebView
        var under: Tab!
        var peek: Tab?

        init() async throws {
            try #require(Store.testing)
            _ = NSApplication.shared
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("peek-front-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try #"{"manifest_version":3,"name":"Peek front","version":"1.0","permissions":["tabs"],"host_permissions":["http://127.0.0.1/*"]}"#
                .write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
            try "<!doctype html><title>probe</title>".write(to: folder.appendingPathComponent("probe.html"), atomically: true, encoding: .utf8)
            try "<!doctype html><title>own</title>".write(to: folder.appendingPathComponent("own.html"), atomically: true, encoding: .utf8)

            owner = Extensions(signIn: UUID())
            context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder))
            context.baseURL = try #require(URL(string: "\(Extensions.scheme)://peek\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))/"))
            context.setPermissionStatus(.grantedExplicitly, for: .tabs)
            context.setPermissionStatus(.grantedExplicitly, for: try WKWebExtension.MatchPattern(string: "http://127.0.0.1/*"))
            try owner.controller.load(context)
            browser = Browser(windowID: UUID())
            owner.follow(browser)
            probe = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: try #require(context.webViewConfiguration))

            under = tab("under")
            browser.lay([under])
            browser.activeID = under.id
            owner.browser = browser
            let window = try #require(owner.window(of: under))
            owner.controller.didFocusWindow(window)

            probe.load(URLRequest(url: context.baseURL.appendingPathComponent("probe.html")))
            let (probe, under, owner, browser) = (probe, under!, owner, browser)
            try #require(try await Loaded.until(10) {
                let ready = (try? await probe.evaluateJavaScript("location.pathname === '/probe.html' && document.readyState === 'complete' && !!chrome.tabs")) as? Bool == true
                return ready && under.address == ExtensionPeekFrontTabTests.page("under") && !under.loading && owner.told(under) == browser.windowID
            })
            _ = try await ExtensionPeekFrontTabTests.call(probe, """
                globalThis.activated = [];
                chrome.tabs.onActivated.addListener(info => activated.push(info.tabId));
                return JSON.stringify({});
                """)
        }

        func tab(_ name: String) -> Tab {
            let configuration = Web.configuration(store: owner.store, extensions: false)
            configuration.webExtensionController = owner.controller
            let tab = Tab(configuration: configuration, factory: .webKitOnly)
            browser.prepare(tab)
            requireNativeWebKitFixture(tab, "ExtensionPeekFrontTabTests").loadHTMLString("<!doctype html><title>\(name)</title>", baseURL: ExtensionPeekFrontTabTests.page(name))
            return tab
        }

        /// A peek, as LinkPeek presents one: a page outside the row, up over
        /// the tab it came from. Its id once the extension is told it is in front.
        func peekUp() async throws -> (peek: Tab, id: Int) {
            let peek = tab("peeked")
            self.peek = peek
            browser.outside.append(peek)
            under.peek = peek
            browser.peeking = peek
            browser.peekFrom = under.id
            let during = try await until(ExtensionPeekFrontTabTests.page("peeked"), activations: 1)
            return (peek, try #require(during["id"] as? Int))
        }

        /// What Bitwarden asks (BrowserApi.getTabFromCurrentWindow).
        func front() async throws -> [String: Any] {
            try await ExtensionPeekFrontTabTests.call(probe, """
                const [tab] = await chrome.tabs.query({active: true, currentWindow: true});
                const all = await chrome.tabs.query({currentWindow: true});
                return JSON.stringify({url: tab ? tab.url : null, id: tab ? tab.id : null,
                    urls: all.map(t => t.url), activated});
                """)
        }

        func until(_ url: URL, activations: Int) async throws -> [String: Any] {
            var last: [String: Any] = [:]
            _ = try await Loaded.until(5) {
                last = (try? await self.front()) ?? [:]
                return last["url"] as? String == url.absoluteString && ((last["activated"] as? [Int])?.count ?? 0) >= activations
            }
            return last
        }

        func ask(_ body: String) async throws -> [String: Any] {
            try await ExtensionPeekFrontTabTests.call(probe, body)
        }

        func tearDown() {
            browser.peeking = nil
            browser.peekFrom = nil
            if let peek { browser.outside.removeAll { $0 === peek } }
            probe.stopLoading()
            owner.unfollow(browser)
            browser.letGo()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(browser.windowID!.uuidString).json"))
            try? owner.controller.unload(context)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    @Test func aPeekIsTheActiveTabOfItsWindowWhileItIsUp() async throws {
        let world = try await World()
        defer { world.tearDown() }
        let (browser, owner, context, under) = (world.browser, world.owner, world.context, world.under!)

        let before = try await world.front()
        #expect(before["url"] as? String == Self.page("under").absoluteString)
        let underID = try #require(before["id"] as? Int)

        let (peek, peekID) = try await world.peekUp()
        let during = try await world.front()
        print("EXTENSION_PEEK_FRONT_DURING " + String(decoding: try JSONSerialization.data(withJSONObject: during, options: [.sortedKeys]), as: UTF8.self))
        #expect(during["url"] as? String == Self.page("peeked").absoluteString)
        #expect(peekID != underID)
        #expect((during["urls"] as? [String])?.contains(Self.page("under").absoluteString) == true)
        #expect((during["activated"] as? [Int])?.last == peekID)
        #expect(owner.adapter(for: peek).isSelected(for: context))
        #expect(!owner.adapter(for: under).isSelected(for: context))
        #expect(owner.adapter(for: peek).indexInWindow(for: context) != NSNotFound)
        #expect(owner.activeAdapter(in: browser)?.tab === peek)

        // Put away: the tab under it is in front again, and told so.
        browser.peeking = nil
        browser.peekFrom = nil
        under.peek = nil
        let after = try await world.until(Self.page("under"), activations: 2)
        print("EXTENSION_PEEK_FRONT_AFTER " + String(decoding: try JSONSerialization.data(withJSONObject: after, options: [.sortedKeys]), as: UTF8.self))
        #expect(after["url"] as? String == Self.page("under").absoluteString)
        #expect(after["id"] as? Int == underID)
        #expect((after["activated"] as? [Int])?.last == underID)
        #expect(owner.adapter(for: under).isSelected(for: context))
        #expect(!owner.adapter(for: peek).isSelected(for: context))
    }

    /// tabs.remove on the active tab, the peek, puts it away; it answered
    /// as if done and the peek stayed.
    @Test func anExtensionClosingThePeekPutsItAway() async throws {
        let world = try await World()
        defer { world.tearDown() }
        let browser = world.browser
        let (peek, peekID) = try await world.peekUp()

        _ = try await world.ask("await chrome.tabs.remove(\(peekID)); return JSON.stringify({});")
        try #require(try await Loaded.until(5) { browser.peeking == nil && !browser.outside.contains { $0 === peek } })
        #expect(world.under.peek == nil)
        #expect(browser.activeID == world.under.id)
        let after = try await world.until(Self.page("under"), activations: 2)
        #expect(after["url"] as? String == Self.page("under").absoluteString)
    }

    /// tabs.update(under, {active: true}) while the peek is up: the tab
    /// under it comes to the front, so the peek is put away; `select` saw
    /// that tab in front already and left the peek up.
    @Test func anExtensionActivatingTheTabUnderThePeekPutsThePeekAway() async throws {
        let world = try await World()
        defer { world.tearDown() }
        let browser = world.browser
        let underID = try #require(try await world.front()["id"] as? Int)
        _ = try await world.peekUp()

        _ = try await world.ask("await chrome.tabs.update(\(underID), {active: true}); return JSON.stringify({});")
        try #require(try await Loaded.until(5) { browser.peeking == nil })
        #expect(browser.activeID == world.under.id)
        let after = try await world.until(Self.page("under"), activations: 2)
        #expect(after["id"] as? Int == underID)
    }

    /// tabs.update(peek, {url: one of its own pages}): the peek is kept as a
    /// tab, keeping its id, and that tab goes to the page. `replaceBlank`
    /// found no place in the row for a peek and did nothing.
    @Test func anExtensionSendingThePeekToItsOwnPageKeepsItAsATab() async throws {
        let world = try await World()
        defer { world.tearDown() }
        let browser = world.browser
        let (peek, peekID) = try await world.peekUp()
        let own = world.context.baseURL.appendingPathComponent("own.html")

        _ = try await world.ask("await chrome.tabs.update(\(peekID), {url: \(String(reflecting: own.absoluteString))}); return JSON.stringify({});")
        try #require(try await Loaded.until(5) {
            browser.tabs.contains { $0.id == peek.id && ($0.pending ?? $0.address)?.absoluteString == own.absoluteString }
        })
        #expect(browser.peeking == nil)
        #expect(!browser.outside.contains { $0.id == peek.id })
        #expect(world.under.peek == nil)
        #expect(browser.activeID == peek.id)
    }

    /// The peek's own page going to an extension's page, as a sign-in
    /// handing back to its extension does (`Tab.go`, `onCross`): kept as a
    /// tab, keeping its id, and that tab goes to the page.
    @Test func thePeekGoingToAnExtensionPageKeepsItAsATab() async throws {
        let world = try await World()
        defer { world.tearDown() }
        let browser = world.browser
        let (peek, _) = try await world.peekUp()
        let own = world.context.baseURL.appendingPathComponent("own.html")

        peek.go(to: own)
        try #require(try await Loaded.until(5) {
            browser.tabs.contains { $0.id == peek.id && ($0.pending ?? $0.address)?.absoluteString == own.absoluteString }
        })
        #expect(browser.peeking == nil)
        #expect(!browser.outside.contains { $0.id == peek.id })
        #expect(world.under.peek == nil)
        #expect(browser.activeID == peek.id)
    }
}

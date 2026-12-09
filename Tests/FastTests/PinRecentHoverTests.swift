import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct PinRecentHoverTests {
    private typealias Reply = @MainActor ([PinItem]) -> Void

    private func world(_ body: (Browser, TabGlance, Tab) throws -> Void) rethrows {
        _ = NSApplication.shared
        let saved = Store.settings.object(forKey: PinList.recentHoverKey)
        Store.settings.removeObject(forKey: PinList.recentHoverKey)
        let id = UUID(), browser = Browser(windowID: id)
        let pin = Tab()
        pin.restore(url: URL(string: "https://recent-hover.test/")!, title: "Recent fixture")
        pin.pin = "recent"
        browser.prepare(pin)
        browser.lay([pin])
        let glance = browser.glance
        defer {
            glance.drop()
            glance.pinLoader = PinList.items
            browser.prefs.pinRecentHover = saved as? Bool ?? false
            Store.settings.set(saved, forKey: PinList.recentHoverKey)
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            browser.tabs.forEach { $0.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        try body(browser, glance, pin)
    }

    private func rows(_ name: String) -> [PinItem] {
        [PinItem(id: name, title: name, detail: "", open: {})]
    }

    @Test func absentAndInvalidStoredValuesStayOffAndExplicitChoicesPersist() {
        world { browser, _, _ in
            #expect(!browser.prefs.pinRecentHover)
            #expect(Store.settings.object(forKey: PinList.recentHoverKey) == nil)
            Store.settings.set("not a boolean", forKey: PinList.recentHoverKey)
            #expect(!Preferences().pinRecentHover)
            browser.prefs.pinRecentHover = true
            #expect(Preferences().pinRecentHover)
            browser.prefs.pinRecentHover = false
            #expect(!Preferences().pinRecentHover)
            #expect(Store.settings.object(forKey: PinList.recentHoverKey) as? Bool == false)
        }
    }

    @Test func theDefaultRejectsTheRealPinOpeningBeforeReadingHistory() {
        world { browser, glance, pin in
            var reads = 0
            glance.pinLoader = { _, _, _, done in reads += 1; done(rows("unexpected")) }
            #expect(PinList.wanted(pin) && PinList.usesRecentItems(pin, in: browser))
            glance.hover(pin.id, true)
            glance.pretendFolder(TabGlance.pinKey(pin.id), true)
            #expect(reads == 0)
            #expect(glance.shown == nil && glance.shownFolder == nil && !glance.searching)
        }
    }

    @Test func disablingRecentItemsKeepsOrdinaryCardsAndPinClicks() throws {
        try world { browser, glance, pin in
            let other = Tab()
            other.restore(url: URL(string: "https://other-hover.test/")!, title: "Ordinary tab")
            browser.prepare(other)
            browser.lay([pin, other])
            browser.activeID = pin.id
            glance.pretend(other.id, true)
            #expect(glance.shown == other.id)
            glance.drop()
            browser.activeID = other.id
            try plainTabClick(pin, in: browser)
            #expect(browser.activeID == pin.id)
            #expect(!browser.prefs.pinRecentHover && glance.shownFolder == nil)
        }
    }

    @Test func anEnabledCardClosesOnTheNewValueBeforePreferencesStoresIt() {
        world { browser, glance, pin in
            browser.prefs.pinRecentHover = true
            glance.pinLoader = { _, _, _, done in done(rows("ready")) }
            glance.pretendFolder(TabGlance.pinKey(pin.id), true)
            #expect(glance.shownFolder == TabGlance.pinKey(pin.id) && glance.searching)
            browser.prefs.pinRecentHover = false
            #expect(glance.shown == nil && glance.shownFolder == nil && !glance.taking)
        }
    }

    @Test func disablingThenReenablingCannotPublishTheEarlierHistoryReply() throws {
        try world { browser, glance, pin in
            var replies: [Reply] = []
            browser.prefs.pinRecentHover = true
            glance.pinLoader = { _, _, _, done in replies.append(done) }
            let key = TabGlance.pinKey(pin.id)
            glance.pretendFolder(key, true)
            try #require(replies.count == 1)
            browser.prefs.pinRecentHover = false
            replies[0](rows("disabled"))
            #expect(glance.shownFolder == nil)
            browser.prefs.pinRecentHover = true
            glance.pretendFolder(key, true)
            try #require(replies.count == 2)
            replies[0](rows("old"))
            #expect(glance.shownFolder == nil)
            replies[1](rows("current"))
            #expect(glance.shownFolder == key && glance.pinItems.first?.id == "current")
        }
    }

    @Test func livePinContentIsNotTheOptionalHistoryFallback() throws {
        try world { browser, glance, pin in
            for address in ["https://mail.google.com/mail/u/0/", "yab://mail", "https://calendar.google.com/calendar/u/0/r"] {
                pin.restore(url: URL(string: address)!, title: "Live fixture")
                #expect(!PinList.usesRecentItems(pin, in: browser), "\(address)")
                #expect(PinList.allowsHover(pin, in: browser), "\(address)")
            }
            pin.restore(url: URL(string: "https://github.com/acme/yab")!, title: "Live folder fixture")
            let nest = Nest(name: "Pull Requests")
            nest.live = Live(source: "github.pulls", host: "github.com", show: LiveGitHub.shownAtFirst)
            let live = Tab()
            live.restore(url: URL(string: "https://github.com/acme/yab/pull/1")!, title: "Pull request")
            live.kept = true
            live.nest = nest
            browser.prepare(live)
            browser.lay([pin, live])
            defer { live.close() }
            #expect(!PinList.usesRecentItems(pin, in: browser))
            #expect(PinList.allowsHover(pin, in: browser))
            pin.restore(url: URL(string: "https://recent-hover.test/")!, title: "First half")
            pin.pin = nil
            let mate = Tab()
            mate.restore(url: URL(string: "https://mate.test/")!, title: "Second half")
            browser.prepare(mate)
            browser.lay([pin, mate])
            browser.splitBook.place = CGRect(x: 0, y: 0, width: 1400, height: 900)
            browser.split(mate, with: pin)
            let pair = try #require(browser.pair(of: pin.id))
            try #require(browser.canPinPair(pair))
            browser.pinPair(pair)
            #expect(!PinList.usesRecentItems(pin, in: browser))
            #expect(PinList.allowsHover(pin, in: browser))
            glance.pinLoader = { _, _, _, done in done(rows("pair")) }
            glance.pretendFolder(TabGlance.pinKey(pin.id), true)
            #expect(glance.shownFolder == TabGlance.pinKey(pin.id))
            browser.prefs.pinRecentHover = true
            browser.prefs.pinRecentHover = false
            #expect(glance.shownFolder == TabGlance.pinKey(pin.id))
        }
    }

    @Test func aPinChangingSourceCannotReviveItsOldHistoryAdmission() throws {
        try world { browser, glance, pin in
            var replies: [Reply] = []
            browser.prefs.pinRecentHover = true
            glance.pinLoader = { _, _, _, done in replies.append(done) }
            let key = TabGlance.pinKey(pin.id)
            glance.pretendFolder(key, true)
            try #require(replies.count == 1)
            pin.restore(url: URL(string: "https://mail.google.com/mail/u/0/")!, title: "Live source")
            browser.prefs.pinRecentHover = false
            browser.prefs.pinRecentHover = true
            replies[0](rows("old history"))
            #expect(glance.shownFolder == nil)
            browser.prefs.pinRecentHover = false
            glance.pretendFolder(key, true)
            try #require(replies.count == 2)
            replies[1](rows("current live content"))
            #expect(glance.shownFolder == key && glance.pinItems.first?.id == "current live content")
        }
    }

    @Test func aNativeSettingCanEnableAndUndoTheSamePreference() throws {
        try world { browser, glance, pin in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let control = NativeControl(file: folder.appendingPathComponent("operations.json"))
            let session = Agents.shared.attach(name: "Pin hover setting test")
            let savedAsking = Store.settings.object(forKey: "agents.asking")
            let asking = browser.prefs.agentsAsking
            browser.prefs.agentsAsking = .bypass
            defer {
                browser.prefs.agentsAsking = asking
                Store.settings.set(savedAsking, forKey: "agents.asking")
                Agents.shared.detach(session.id)
                try? FileManager.default.removeItem(at: folder)
            }
            @MainActor func call(_ verb: String, _ values: [String: Any] = [:]) -> [String: Any] {
                var request = values; request["session"] = session.id
                var result: [String: Any] = [:]
                control.handle("agent-native-" + verb, request: request, browser: browser) { result = $0 }
                return result
            }
            let context = call("context", ["section": "settings"])
            let setting = try #require((context["settings"] as? [[String: Any]])?.first { $0["id"] as? String == "pin-recent-hover" })
            let request: [String: Any] = ["action": "settings.set.pin-recent-hover", "target": ["kind": "application", "id": "app"],
                "arguments": ["value": true], "expectedVersion": try #require(setting["resourceVersion"]), "requestId": UUID().uuidString]
            let applied = call("apply", request)
            #expect(applied["status"] as? String == "verified")
            #expect(browser.prefs.pinRecentHover && Preferences().pinRecentHover)
            glance.pinLoader = { _, _, _, done in done(rows("native setting")) }
            glance.pretendFolder(TabGlance.pinKey(pin.id), true)
            #expect(glance.shownFolder == TabGlance.pinKey(pin.id))
            let operation = try #require(applied["operationId"] as? String)
            #expect(call("undo", ["changeId": operation])["undone"] as? Bool == true)
            #expect(!browser.prefs.pinRecentHover && !Preferences().pinRecentHover)
            #expect(glance.shownFolder == nil && !glance.taking)
            for text in ["turn on Recent here", "disable favorite hover", "enable pin hover previews"] {
                #expect(TaskWords.nativeRequest(text), "\(text)")
            }
        }
    }

    @Test func registeredWindowsObserveTheSameChoice() throws {
        try world { first, _, _ in
            try #require(Store.unitTests)
            let secondID = UUID(), second = Browser(windowID: secondID)
            let windows = [NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false),
                           NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)]
            windows.forEach { $0.isReleasedWhenClosed = false }
            let browsers = [first, second]
            for (window, browser) in zip(windows, browsers) { BrowserWindows.shared.register(window, for: browser) }
            defer {
                for (window, browser) in zip(windows, browsers) {
                    BrowserWindows.shared.forgetForTests(browser)
                    window.close()
                }
                second.dozing?.invalidate()
                second.stuck.timer?.invalidate()
                second.pressure?.cancel()
                try? FileManager.default.removeItem(at: Store.file("session-window-\(secondID.uuidString).json"))
                Store.settings.removeObject(forKey: "window.\(secondID.uuidString).space")
            }
            first.prefs.pinRecentHover = true
            #expect(second.prefs.pinRecentHover)
            second.prefs.pinRecentHover = false
            #expect(!first.prefs.pinRecentHover)
        }
    }
}

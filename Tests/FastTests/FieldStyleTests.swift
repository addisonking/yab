import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct FieldStyleTests {
    @Test func arcRequiresAnExplicitChoiceAndKeepsTheCompactSwitch() throws {
        let suite = "FieldStyleTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        #expect(FieldStyle.read(from: store) == .full)
        store.set(true, forKey: "field.compact")
        #expect(FieldStyle.read(from: store) == .compact)
        store.set("yes", forKey: "field.arc")
        #expect(FieldStyle.read(from: store) == .compact)
        FieldStyle.arc.save(to: store)
        #expect(store.bool(forKey: "field.compact"))
        #expect(FieldStyle.read(from: store) == .arc)
        store.set(false, forKey: "field.compact")
        #expect(FieldStyle.read(from: store) == .full)
        FieldStyle.compact.save(to: store)
        #expect(FieldStyle.read(from: store) == .compact)
        FieldStyle.full.save(to: store)
        #expect(!store.bool(forKey: "field.compact"))
    }

    @Test func settingsAndNativeRequestsFindTheField() throws {
        let row = try #require(SettingsItem.all.first { $0.id == "field-size" })
        #expect(row.score("arc command bar") != nil)
        for text in ["Switch the command bar to Arc", "set the field to compact", "use the full omnibox"] {
            #expect(TaskWords.nativeRequest(text))
            #expect(TaskWords.strength(text) == .strong)
        }
        #expect(!TaskWords.nativeRequest("How do I switch to the Arc command bar?"))
        #expect(!TaskWords.nativeRequest("Set the first field to my name"))
    }

    @Test func nativeChoiceAndUndoReachBothWindowsAndPersist() throws {
        try #require(Store.unitTests)
        _ = NSApplication.shared
        let store = Store.settings
        let compact = store.object(forKey: "field.compact"), arc = store.object(forKey: "field.arc")
        let original = FieldStyle.read(from: store)
        let browsers = [Browser(windowID: UUID()), Browser(windowID: UUID())]
        let windows = browsers.map { browser in
            let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            BrowserWindows.shared.register(window, for: browser)
            return window
        }
        let first = browsers[0], second = browsers[1]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let control = NativeControl(file: folder.appendingPathComponent("operations.json"))
        let session = Agents.shared.attach(name: "Field style setting test")
        defer {
            Agents.shared.detach(session.id)
            first.prefs.fieldStyle = original
            store.set(compact, forKey: "field.compact")
            store.set(arc, forKey: "field.arc")
            for (window, browser) in zip(windows, browsers) {
                BrowserWindows.shared.forgetForTests(browser)
                window.close()
                browser.dozing?.invalidate()
                browser.stuck.timer?.invalidate()
                browser.pressure?.cancel()
                (browser.tabs + browser.parkedTabs).forEach { $0.close() }
                if let id = browser.windowID {
                    try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
                    store.removeObject(forKey: "window.\(id.uuidString).space")
                }
            }
            try? FileManager.default.removeItem(at: folder)
        }
        @MainActor func call(_ verb: String, _ values: [String: Any]) -> [String: Any] {
            var request = values
            request["session"] = session.id
            var result: [String: Any] = [:]
            control.handle("agent-native-" + verb, request: request, browser: first) { result = $0 }
            return result
        }
        @MainActor func selectArc() throws -> String {
            let context = call("context", ["section": "settings", "query": "command bar"])
            let row = try #require((context["settings"] as? [[String: Any]])?.first { $0["id"] as? String == "field-size" })
            #expect(row["value"] as? String == "compact")
            let schema = try #require(row["valueSchema"] as? [String: Any])
            #expect(schema["enum"] as? [String] == ["full", "compact", "arc"])
            let applied = call("apply", ["action": "settings.set.field-size", "target": ["kind": "application", "id": "app"],
                "arguments": ["value": "arc"], "expectedVersion": try #require(row["resourceVersion"]), "requestId": UUID().uuidString])
            #expect(applied["status"] as? String == "verified")
            return try #require(applied["operationId"] as? String)
        }
        second.prefs.compactField = true
        #expect(first.prefs.fieldStyle == .compact)
        let operation = try selectArc()
        #expect(first.prefs.arcField && second.prefs.arcField && second.prefs.compactField)
        #expect(Preferences().fieldStyle == .arc)
        #expect(call("undo", ["changeId": operation])["undone"] as? Bool == true)
        #expect(first.prefs.fieldStyle == .compact && second.prefs.fieldStyle == .compact)
        #expect(Preferences().fieldStyle == .compact)

        // A later edit in another window invalidates undo, even after returning to Arc.
        let stale = try selectArc()
        second.prefs.compactField = false
        #expect(first.prefs.fieldStyle == .full)
        second.prefs.fieldStyle = .arc
        #expect(call("undo", ["changeId": stale])["status"] as? String == "conflict")
        #expect(first.prefs.arcField && second.prefs.arcField)
        first.prefs.compactField = true
        #expect(second.prefs.fieldStyle == .compact)
    }

    @Test func arcKeepsSiteSearchAndFitsShortWindows() {
        #expect(Omnibox.arcRoom(count: 0, footed: false) == 0)
        #expect(Omnibox.arcRoom(count: 0, footed: true) == FieldFoot.room)
        #expect(Omnibox.arcRoom(count: 1, footed: true) == 68 + FieldFoot.room)
        #expect(Omnibox.arcRoom(count: 9, footed: false) == 268)
        #expect(Omnibox.compactTop(in: 800, arc: true) == 280)
        for height in [CGFloat(300), 460, 640, 1000] {
            let top = Omnibox.compactTop(in: height, pageTop: 30, pageBottom: 24, arc: true)
            let room = Omnibox.compactRoom(in: height, pageTop: 30, pageBottom: 24, arc: true)
            #expect(top >= 30)
            #expect(top + Omnibox.arcFieldHeight + room <= height - 24)
        }
    }

    @Test func arcKeepsAmbiguousAddressesAndNonPageDetails() throws {
        let first = try #require(URL(string: "https://first.test/"))
        let second = try #require(URL(string: "https://second.test/"))
        let tab = Suggestion(key: "Inbox", title: "first.test", url: first, kind: .open)
        let history = Suggestion(key: "second.test", title: "Inbox", url: second, kind: .visited)
        #expect(Omnibox.arcHidesAddress(tab, lead: "Inbox", among: [tab]))
        for row in [tab, history] {
            #expect(!Omnibox.arcHidesAddress(row, lead: "Inbox", among: [tab, history]))
        }
        for kind in [Suggestion.Kind.search, .site("example")] {
            let search = Suggestion(key: "Yab", title: "Example", url: first, kind: kind)
            #expect(!Omnibox.arcHidesAddress(search, lead: "Yab", among: [search]))
        }
    }

    @Test func fontIsLocalToEachEditor() {
        let first = FieldWords(frame: .zero)
        let other = FieldWords(frame: .zero)
        first.set("Open tab", faint: false)
        first.font = FieldWords.arcFont
        #expect(first.font.pointSize == 18)
        #expect(other.font.pointSize == 20)
        #expect(first.words == "Open tab")
    }
}
